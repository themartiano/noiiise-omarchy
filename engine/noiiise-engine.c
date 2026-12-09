/*
 * noiiise-engine: plays Noiiise noise into PipeWire.
 *
 * The Omarchy shell starts one engine and talks to it over stdin, one command
 * per line:
 *
 *   play | pause | brightness <0..1> | volume <0.01..1> | mono <0|1> | quit
 *
 * and reads one JSON event per line from stdout:
 *
 *   {"event":"ready","version":"…"}
 *   {"event":"stream","open":true|false}
 *   {"event":"error","message":"…"}
 *
 * While noise plays (and while a pause fades out) the engine runs `pw-cat`
 * and writes float stereo PCM into its stdin through a small pipe, so a
 * change of volume or brightness is heard within ~50 ms. Once a pause has
 * faded to exact silence the stream closes, so an idle Noiiise keeps no
 * audio device awake. End of stdin (the shell went away) fades out and exits.
 *
 * Options, for tests and tinkering:
 *   --target <node>   pass to pw-cat --target (e.g. a null sink)
 *   --stdout          write PCM to stdout and events to stderr, no pw-cat
 *   --seconds <n>     with --stdout: render n seconds, then exit
 *   --play --brightness <x> --volume <x>   initial state
 */
#define _GNU_SOURCE
#include "noiiise.h"

#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/random.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#ifndef NOIIISE_VERSION
#define NOIIISE_VERSION "dev"
#endif

#define RATE 48000
#define BLOCK 240               /* 5 ms */
#define PIPE_BYTES 8192         /* ~21 ms of stereo float */
#define TAIL_BLOCKS 10          /* silence written after a fade ends */
#define RESTART_LIMIT 5

extern char **environ;

static nz_dsp dsp;
static FILE *events;
static volatile sig_atomic_t terminate_requested = 0;

static struct {
    double brightness, volume;
    bool playing, mono;
    const char *target;
    bool to_stdout;
    double seconds;
} state = {NZ_BRIGHTNESS_DEFAULT, NZ_VOLUME_DEFAULT, false, false, NULL, false, 0};

static struct {
    pid_t pid;
    int fd;
    int tail;             /* silent blocks still to write before closing */
    int restarts;
    struct timespec retry_at;
    float buffer[BLOCK * 2];
    size_t pending;       /* bytes of buffer not yet written */
    size_t offset;
} stream = {-1, -1, 0, 0, {0, 0}, {0}, 0, 0};

static void emit(const char *json) {
    fputs(json, events);
    fputc('\n', events);
    fflush(events);
}

static void emit_error(const char *message) {
    char line[512];
    char clean[400];
    size_t j = 0;
    for (size_t i = 0; message[i] && j < sizeof clean - 2; i++) {
        char c = message[i];
        if (c == '"' || c == '\\') clean[j++] = '\\';
        clean[j++] = (c == '\n' || c == '\r' || (unsigned char)c < 0x20) ? ' ' : c;
    }
    clean[j] = 0;
    snprintf(line, sizeof line, "{\"event\":\"error\",\"message\":\"%s\"}", clean);
    emit(line);
}

static void apply_targets(void) { nz_dsp_set_targets(&dsp, state.brightness, state.volume, state.playing); }

static double now_seconds(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec / 1e9;
}

static void reap(void) {
    int status;
    pid_t pid;
    while ((pid = waitpid(-1, &status, WNOHANG)) > 0) {
        if (pid == stream.pid) stream.pid = -1;
    }
}

static void close_stream(bool announce) {
    if (stream.fd >= 0) close(stream.fd);
    stream.fd = -1;
    stream.pending = 0;
    stream.offset = 0;
    stream.tail = 0;
    reap();
    if (announce) emit("{\"event\":\"stream\",\"open\":false}");
}

static bool open_stream(void) {
    int fds[2];
    if (pipe2(fds, O_CLOEXEC) != 0) {
        emit_error("could not create the audio pipe");
        return false;
    }
    fcntl(fds[1], F_SETPIPE_SZ, PIPE_BYTES);

    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_adddup2(&actions, fds[0], STDIN_FILENO);
    /* pw-cat must not write into our event stream. */
    posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0);

    char target_arg[256];
    char *argv[24];
    int n = 0;
    argv[n++] = "pw-cat";
    argv[n++] = "--playback";
    argv[n++] = "--raw";
    argv[n++] = "--rate=48000";
    argv[n++] = "--channels=2";
    argv[n++] = "--format=f32";
    argv[n++] = "--latency=30ms";
    argv[n++] = "--media-role=Music";
    argv[n++] = "-P";
    argv[n++] = "{ application.name = \"Noiiise\" application.id = \"martiano.noiiise\" "
                "application.icon-name = \"audio-volume-high\" media.name = \"Noise\" "
                "node.name = \"noiiise\" node.description = \"Noiiise\" }";
    if (state.target) {
        snprintf(target_arg, sizeof target_arg, "--target=%s", state.target);
        argv[n++] = target_arg;
    }
    argv[n++] = "-";
    argv[n] = NULL;

    pid_t pid;
    int err = posix_spawnp(&pid, "pw-cat", &actions, NULL, argv, environ);
    posix_spawn_file_actions_destroy(&actions);
    close(fds[0]);
    if (err != 0) {
        close(fds[1]);
        emit_error(err == ENOENT ? "pw-cat was not found; install pipewire" : "could not start pw-cat");
        return false;
    }
    fcntl(fds[1], F_SETFL, fcntl(fds[1], F_GETFL) | O_NONBLOCK);
    stream.pid = pid;
    stream.fd = fds[1];
    stream.pending = 0;
    stream.offset = 0;
    stream.tail = 0;
    emit("{\"event\":\"stream\",\"open\":true}");
    return true;
}

static bool wants_stream(void) { return state.playing || !nz_dsp_is_silent(&dsp); }

static void render_block(void) {
    if (nz_dsp_is_silent(&dsp)) {
        memset(stream.buffer, 0, sizeof stream.buffer);
        if (stream.tail > 0) stream.tail--;
    } else {
        nz_dsp_render_interleaved(&dsp, stream.buffer, BLOCK);
        if (nz_dsp_is_silent(&dsp)) stream.tail = TAIL_BLOCKS;
    }
    stream.pending = sizeof stream.buffer;
    stream.offset = 0;
}

/* Write what the pipe takes, a few blocks at most, so commands and signals
 * are never kept waiting behind a fast reader. False when pw-cat went away. */
static bool pump(void) {
    for (int blocks = 0; blocks < 8;) {
        if (stream.pending == 0) {
            blocks++;
            if (!state.playing && nz_dsp_is_silent(&dsp) && stream.tail == 0) {
                close_stream(true);
                return true;
            }
            render_block();
        }
        ssize_t wrote = write(stream.fd, (char *)stream.buffer + stream.offset, stream.pending);
        if (wrote < 0) {
            if (errno == EAGAIN || errno == EWOULDBLOCK) return true;
            if (errno == EINTR) continue;
            return false;
        }
        stream.offset += (size_t)wrote;
        stream.pending -= (size_t)wrote;
    }
    return true;
}

static bool parse_unit(const char *text, double *out) {
    char *end;
    double value = strtod(text, &end);
    if (end == text || !isfinite(value)) return false;
    *out = value;
    return true;
}

/* Returns false on quit. */
static bool handle_command(char *line) {
    char *argument = strchr(line, ' ');
    if (argument) *argument++ = 0;
    double value;
    if (strcmp(line, "play") == 0) {
        state.playing = true;
        stream.restarts = 0;
    } else if (strcmp(line, "pause") == 0) {
        state.playing = false;
    } else if (strcmp(line, "toggle") == 0) {
        state.playing = !state.playing;
        stream.restarts = 0;
    } else if (strcmp(line, "brightness") == 0 && argument && parse_unit(argument, &value)) {
        state.brightness = nz_brightness_clamp(value);
    } else if (strcmp(line, "volume") == 0 && argument && parse_unit(argument, &value)) {
        state.volume = nz_volume_clamp(value);
    } else if (strcmp(line, "mono") == 0 && argument) {
        state.mono = atoi(argument) != 0;
        nz_dsp_set_mono(&dsp, state.mono);
    } else if (strcmp(line, "quit") == 0) {
        return false;
    } else if (line[0]) {
        emit_error("unknown command");
    }
    apply_targets();
    return true;
}

static void on_terminate(int signal_number) {
    (void)signal_number;
    terminate_requested = 1;
}

static int run_stdout(void) {
    /* Offline render: PCM on stdout, for tests and the website's reference. */
    long frames_left = state.seconds > 0 ? (long)(state.seconds * RATE) : -1;
    float buffer[BLOCK * 2];
    while (frames_left != 0 && !terminate_requested) {
        int frames = BLOCK;
        if (frames_left > 0 && frames_left < frames) frames = (int)frames_left;
        nz_dsp_render_interleaved(&dsp, buffer, frames);
        if (fwrite(buffer, sizeof(float) * 2, (size_t)frames, stdout) != (size_t)frames) return 1;
        if (frames_left > 0) frames_left -= frames;
    }
    fflush(stdout);
    return 0;
}

int main(int argc, char **argv) {
    events = stdout;
    for (int i = 1; i < argc; i++) {
        double value;
        if (strcmp(argv[i], "--target") == 0 && i + 1 < argc) state.target = argv[++i];
        else if (strcmp(argv[i], "--stdout") == 0) state.to_stdout = true;
        else if (strcmp(argv[i], "--play") == 0) state.playing = true;
        else if (strcmp(argv[i], "--seconds") == 0 && i + 1 < argc && parse_unit(argv[i + 1], &value)) { state.seconds = value; i++; }
        else if (strcmp(argv[i], "--brightness") == 0 && i + 1 < argc && parse_unit(argv[i + 1], &value)) { state.brightness = value; i++; }
        else if (strcmp(argv[i], "--volume") == 0 && i + 1 < argc && parse_unit(argv[i + 1], &value)) { state.volume = value; i++; }
        else if (strcmp(argv[i], "--version") == 0) { puts(NOIIISE_VERSION); return 0; }
        else {
            fprintf(stderr, "usage: noiiise-engine [--target NODE] [--stdout [--seconds N]] [--play] [--brightness X] [--volume X]\n");
            return 2;
        }
    }
    if (state.to_stdout) events = stderr;

    uint64_t seed = 0;
    if (getrandom(&seed, sizeof seed, 0) != sizeof seed) seed = (uint64_t)time(NULL) ^ ((uint64_t)getpid() << 32);
    if (state.to_stdout && getenv("NOIIISE_SEED")) seed = strtoull(getenv("NOIIISE_SEED"), NULL, 0);
    nz_dsp_init(&dsp, RATE, seed, state.brightness);
    state.brightness = nz_brightness_clamp(state.brightness);
    state.volume = nz_volume_clamp(state.volume);
    apply_targets();

    signal(SIGPIPE, SIG_IGN);
    struct sigaction action = {0};
    action.sa_handler = on_terminate;
    sigaction(SIGTERM, &action, NULL);
    sigaction(SIGINT, &action, NULL);
    /* Never outlive the shell that started us. */
    prctl(PR_SET_PDEATHSIG, SIGTERM);

    if (state.to_stdout) return run_stdout();

    char ready[128];
    snprintf(ready, sizeof ready, "{\"event\":\"ready\",\"version\":\"%s\"}", NOIIISE_VERSION);
    emit(ready);

    char line[256];
    size_t line_length = 0;
    bool input_open = true;
    double retry_at = 0;

    double terminate_deadline = 0;
    for (;;) {
        if (terminate_requested && input_open) {
            /* Asked to stop: fade out like a pause, then leave (0.5 s at most). */
            input_open = false;
            state.playing = false;
            apply_targets();
            terminate_deadline = now_seconds() + 0.5;
        }
        if (terminate_deadline > 0 && now_seconds() > terminate_deadline) break;
        reap();
        if (stream.fd < 0 && wants_stream() && now_seconds() >= retry_at) {
            if (!open_stream()) {
                /* Nothing to play into: forget the request rather than spin. */
                state.playing = false;
                apply_targets();
                nz_dsp_silence(&dsp);
                emit("{\"event\":\"stopped\"}");
            }
        }
        if (!input_open && !wants_stream() && stream.fd < 0) break;

        struct pollfd fds[2];
        int count = 0;
        int input_index = -1, stream_index = -1;
        if (input_open) {
            fds[count] = (struct pollfd){.fd = STDIN_FILENO, .events = POLLIN};
            input_index = count++;
        }
        if (stream.fd >= 0) {
            fds[count] = (struct pollfd){.fd = stream.fd, .events = POLLOUT};
            stream_index = count++;
        }
        int timeout = -1;
        if (stream.fd < 0 && wants_stream()) {
            double wait = retry_at - now_seconds();
            timeout = wait > 0 ? (int)(wait * 1000) + 1 : 0;
        }
        int ready_count = poll(fds, (nfds_t)count, timeout);
        if (ready_count < 0) {
            if (errno == EINTR) continue;
            break;
        }

        if (input_index >= 0 && (fds[input_index].revents & (POLLIN | POLLHUP | POLLERR))) {
            char chunk[256];
            ssize_t got = read(STDIN_FILENO, chunk, sizeof chunk);
            if (got <= 0) {
                if (got < 0 && errno == EINTR) continue;
                /* The shell is gone: fade out, then leave. */
                input_open = false;
                state.playing = false;
                apply_targets();
            } else {
                bool keep_going = true;
                for (ssize_t i = 0; i < got && keep_going; i++) {
                    char c = chunk[i];
                    if (c == '\n') {
                        line[line_length] = 0;
                        keep_going = handle_command(line);
                        line_length = 0;
                    } else if (line_length < sizeof line - 1) {
                        line[line_length++] = c;
                    }
                }
                if (!keep_going) {
                    input_open = false;
                    state.playing = false;
                    apply_targets();
                }
            }
        }

        if (stream_index >= 0 && stream.fd >= 0 && (fds[stream_index].revents & (POLLOUT | POLLERR | POLLHUP))) {
            if (!pump()) {
                /* pw-cat died (PipeWire restarted, device vanished). */
                close_stream(true);
                if (state.playing && ++stream.restarts <= RESTART_LIMIT) {
                    retry_at = now_seconds() + 0.5 * stream.restarts;
                } else if (state.playing) {
                    state.playing = false;
                    apply_targets();
                    nz_dsp_silence(&dsp);
                    emit_error("the audio stream keeps failing; playback stopped");
                    emit("{\"event\":\"stopped\"}");
                } else {
                    nz_dsp_silence(&dsp);
                }
            }
        }
    }

    close_stream(false);
    if (stream.pid > 0) {
        kill(stream.pid, SIGTERM);
        waitpid(stream.pid, NULL, 0);
    }
    return 0;
}
