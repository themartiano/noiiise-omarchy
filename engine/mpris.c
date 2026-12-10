/*
 * A minimal MPRIS player over a hand-rolled D-Bus connection: SASL EXTERNAL
 * on the session bus socket, then little-endian messages. It answers method
 * calls on /org/mpris/MediaPlayer2 (Play, Pause, PlayPause, Stop, Raise,
 * Properties.Get/GetAll/Set, Introspect, Ping) and announces changes with
 * PropertiesChanged. Requests go to the engine through mpris_request(); the
 * state it shows comes back through mpris_publish(), so the shell stays the
 * one place that decides what plays.
 */
#define _GNU_SOURCE
#include "mpris.h"

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

#define BUS_NAME "org.mpris.MediaPlayer2.noiiise"
#define OBJECT_PATH "/org/mpris/MediaPlayer2"
#define ROOT_IFACE "org.mpris.MediaPlayer2"
#define PLAYER_IFACE "org.mpris.MediaPlayer2.Player"
#define PROPS_IFACE "org.freedesktop.DBus.Properties"
#define TRACK_ID "/org/noiiise/track/noise"
#define MAX_MESSAGE (1u << 20)

enum { METHOD_CALL = 1, METHOD_RETURN = 2, ERROR = 3, SIGNAL = 4 };
enum { NO_REPLY_EXPECTED = 1 };
enum { F_PATH = 1, F_INTERFACE = 2, F_MEMBER = 3, F_ERROR_NAME = 4, F_REPLY_SERIAL = 5,
       F_DESTINATION = 6, F_SENDER = 7, F_SIGNATURE = 8 };

static int bus = -1;
static uint32_t serial = 0;

static struct {
    unsigned char *data;
    size_t length, capacity;
} in, out;
/* Bytes of an oversized message still to throw away as they arrive. */
static uint64_t skipping = 0;

static struct {
    bool playing;
    double volume;
    char title[128];
    bool known;
} shown;

/* --- writing ---------------------------------------------------------- */

typedef struct {
    unsigned char data[8192];
    size_t n;
    bool full;
} buf;

static void put(buf *b, const void *p, size_t n) {
    if (b->full || b->n + n > sizeof b->data) { b->full = true; return; }
    memcpy(b->data + b->n, p, n);
    b->n += n;
}
static void pad(buf *b, size_t align) {
    static const unsigned char zero[8];
    if (b->n % align) put(b, zero, align - b->n % align);
}
static void put_u8(buf *b, uint8_t v) { put(b, &v, 1); }
static void put_u32(buf *b, uint32_t v) {
    unsigned char le[4] = {v & 0xff, (v >> 8) & 0xff, (v >> 16) & 0xff, v >> 24};
    pad(b, 4);
    put(b, le, 4);
}
static void put_u64(buf *b, uint64_t v) {
    unsigned char le[8];
    for (int i = 0; i < 8; i++) le[i] = (unsigned char)(v >> (8 * i));
    pad(b, 8);
    put(b, le, 8);
}
static void put_double(buf *b, double v) {
    uint64_t bits;
    memcpy(&bits, &v, sizeof bits);
    put_u64(b, bits);
}
static void put_string(buf *b, const char *s) {
    size_t n = strlen(s);
    put_u32(b, (uint32_t)n);
    put(b, s, n + 1);
}
static void put_signature(buf *b, const char *s) {
    size_t n = strlen(s);
    put_u8(b, (uint8_t)n);
    put(b, s, n + 1);
}

/* An array: its length is patched in at the end, and excludes the padding
 * between the length and the first element. */
typedef struct { size_t at, start; } array;
static array array_begin(buf *b, size_t element_align) {
    array a;
    put_u32(b, 0);
    a.at = b->n - 4;
    pad(b, element_align);
    a.start = b->n;
    return a;
}
static void array_end(buf *b, array a) {
    if (b->full) return;
    uint32_t length = (uint32_t)(b->n - a.start);
    unsigned char le[4] = {length & 0xff, (length >> 8) & 0xff, (length >> 16) & 0xff, length >> 24};
    memcpy(b->data + a.at, le, 4);
}

static void variant_bool(buf *b, bool v) { put_signature(b, "b"); put_u32(b, v ? 1 : 0); }
static void variant_double(buf *b, double v) { put_signature(b, "d"); put_double(b, v); }
static void variant_string(buf *b, const char *v) { put_signature(b, "s"); put_string(b, v); }
static void variant_empty_strings(buf *b) {
    put_signature(b, "as");
    array a = array_begin(b, 4);
    array_end(b, a);
}

static void dict_key(buf *b, const char *key) {
    pad(b, 8);
    put_string(b, key);
}

/* --- the connection ----------------------------------------------------- */

/* Room for n more bytes, or false: a message goes out whole or not at all,
 * so a reader that never reads costs replies, never the stream's framing. */
static bool out_reserve(size_t n) {
    if (out.length + n <= out.capacity) return true;
    size_t capacity = out.capacity ? out.capacity * 2 : 16384;
    while (capacity < out.length + n) capacity *= 2;
    if (capacity > 4 * MAX_MESSAGE) return false;
    unsigned char *grown = realloc(out.data, capacity);
    if (!grown) return false;
    out.data = grown;
    out.capacity = capacity;
    return true;
}
static void out_append(const unsigned char *p, size_t n) {
    memcpy(out.data + out.length, p, n);
    out.length += n;
}

static void header_field_string(buf *h, uint8_t code, const char *type, const char *value) {
    pad(h, 8);
    put_u8(h, code);
    put_signature(h, type);
    if (type[0] == 'g') put_signature(h, value);
    else put_string(h, value);
}

static uint32_t send_message(uint8_t type, uint8_t flags, const char *path, const char *iface,
                             const char *member, const char *destination, uint32_t reply_to,
                             const char *error_name, const char *signature, const buf *body) {
    if (bus < 0 || (body && body->full)) return 0;
    buf h = {.n = 0};
    put_u8(&h, 'l');
    put_u8(&h, type);
    put_u8(&h, flags);
    put_u8(&h, 1);
    put_u32(&h, body ? (uint32_t)body->n : 0);
    put_u32(&h, ++serial);
    array fields = array_begin(&h, 8);
    if (path) header_field_string(&h, F_PATH, "o", path);
    if (iface) header_field_string(&h, F_INTERFACE, "s", iface);
    if (member) header_field_string(&h, F_MEMBER, "s", member);
    if (error_name) header_field_string(&h, F_ERROR_NAME, "s", error_name);
    if (reply_to) {
        pad(&h, 8);
        put_u8(&h, F_REPLY_SERIAL);
        put_signature(&h, "u");
        put_u32(&h, reply_to);
    }
    if (destination) header_field_string(&h, F_DESTINATION, "s", destination);
    if (signature && signature[0]) header_field_string(&h, F_SIGNATURE, "g", signature);
    array_end(&h, fields);
    pad(&h, 8);
    if (h.full || !out_reserve(h.n + (body ? body->n : 0))) return 0;
    out_append(h.data, h.n);
    if (body) out_append(body->data, body->n);
    return serial;
}

static void flush(void) {
    while (bus >= 0 && out.length > 0) {
        ssize_t sent = send(bus, out.data, out.length, MSG_NOSIGNAL);
        if (sent < 0) {
            if (errno == EINTR) continue;
            if (errno == EAGAIN || errno == EWOULDBLOCK) return;
            close(bus);
            bus = -1;
            return;
        }
        memmove(out.data, out.data + sent, out.length - (size_t)sent);
        out.length -= (size_t)sent;
    }
}

/* --- reading ------------------------------------------------------------ */

typedef struct {
    const unsigned char *d;
    size_t n, p;
    bool bad;
} reader;

static void r_align(reader *r, size_t align) {
    size_t next = (r->p + align - 1) / align * align;
    if (next > r->n) r->bad = true;
    else r->p = next;
}
static uint8_t r_u8(reader *r) {
    if (r->bad || r->p + 1 > r->n) { r->bad = true; return 0; }
    return r->d[r->p++];
}
static uint32_t r_u32(reader *r) {
    r_align(r, 4);
    if (r->bad || r->p + 4 > r->n) { r->bad = true; return 0; }
    const unsigned char *q = r->d + r->p;
    r->p += 4;
    return (uint32_t)q[0] | (uint32_t)q[1] << 8 | (uint32_t)q[2] << 16 | (uint32_t)q[3] << 24;
}
static double r_double(reader *r) {
    r_align(r, 8);
    if (r->bad || r->p + 8 > r->n) { r->bad = true; return 0; }
    uint64_t bits = 0;
    for (int i = 7; i >= 0; i--) bits = bits << 8 | r->d[r->p + (size_t)i];
    r->p += 8;
    double v;
    memcpy(&v, &bits, sizeof v);
    return v;
}
/* Strings point into the message, which is NUL-terminated by the protocol. */
static const char *r_string_of(reader *r, size_t length) {
    if (r->bad || r->p + length + 1 > r->n || r->d[r->p + length] != 0
        || memchr(r->d + r->p, 0, length) != NULL) { r->bad = true; return ""; }
    const char *s = (const char *)r->d + r->p;
    r->p += length + 1;
    return s;
}
static const char *r_string(reader *r) { uint32_t n = r_u32(r); return r_string_of(r, n); }
static const char *r_signature(reader *r) { uint8_t n = r_u8(r); return r_string_of(r, n); }

typedef struct {
    uint8_t type, flags;
    uint32_t serial, reply_serial;
    const char *path, *iface, *member, *sender, *signature;
    reader body;
} message;

static bool parse_header(const unsigned char *d, size_t total, size_t fields_end, size_t body_at, message *m) {
    reader r = {d, fields_end, 16, false};
    m->type = d[1];
    m->flags = d[2];
    m->serial = (uint32_t)d[8] | (uint32_t)d[9] << 8 | (uint32_t)d[10] << 16 | (uint32_t)d[11] << 24;
    m->reply_serial = 0;
    m->path = m->iface = m->member = m->sender = NULL;
    m->signature = "";
    while (!r.bad && r.p < fields_end) {
        r_align(&r, 8);
        if (r.bad || r.p >= fields_end) break;
        uint8_t code = r_u8(&r);
        const char *type = r_signature(&r);
        if (r.bad) return false;
        if (strcmp(type, "s") == 0 || strcmp(type, "o") == 0) {
            const char *value = r_string(&r);
            if (code == F_PATH) m->path = value;
            else if (code == F_INTERFACE) m->iface = value;
            else if (code == F_MEMBER) m->member = value;
            else if (code == F_SENDER) m->sender = value;
        } else if (strcmp(type, "g") == 0) {
            const char *value = r_signature(&r);
            if (code == F_SIGNATURE) m->signature = value;
        } else if (strcmp(type, "u") == 0) {
            uint32_t value = r_u32(&r);
            if (code == F_REPLY_SERIAL) m->reply_serial = value;
        } else if (type[0] && !type[1] && strchr("ybnqixtdh", type[0])) {
            /* A field we don't know, of a fixed-size type: skip it. */
            size_t size = strchr("y", type[0]) ? 1 : strchr("nq", type[0]) ? 2 : strchr("bihu", type[0]) ? 4 : 8;
            r_align(&r, size);
            if (r.bad || r.p + size > fields_end) return false;
            r.p += size;
        } else {
            return false;
        }
    }
    if (r.bad) return false;
    m->body = (reader){d + body_at, total - body_at, 0, false};
    return true;
}

/* --- the player --------------------------------------------------------- */

static void put_metadata(buf *b) {
    put_signature(b, "a{sv}");
    array a = array_begin(b, 8);
    dict_key(b, "mpris:trackid");
    put_signature(b, "o");
    put_string(b, TRACK_ID);
    dict_key(b, "xesam:title");
    variant_string(b, shown.title[0] ? shown.title : "Noise");
    dict_key(b, "xesam:artist");
    put_signature(b, "as");
    array artists = array_begin(b, 4);
    put_string(b, "Noiiise");
    array_end(b, artists);
    array_end(b, a);
}

/* Writes the property's value as a variant; false if there is no such one. */
static bool put_property(buf *b, const char *iface, const char *name) {
    if (strcmp(iface, ROOT_IFACE) == 0) {
        if (strcmp(name, "CanQuit") == 0) variant_bool(b, false);
        else if (strcmp(name, "CanRaise") == 0) variant_bool(b, true);
        else if (strcmp(name, "HasTrackList") == 0) variant_bool(b, false);
        else if (strcmp(name, "Identity") == 0) variant_string(b, "Noiiise");
        else if (strcmp(name, "SupportedUriSchemes") == 0) variant_empty_strings(b);
        else if (strcmp(name, "SupportedMimeTypes") == 0) variant_empty_strings(b);
        else return false;
        return true;
    }
    if (strcmp(iface, PLAYER_IFACE) == 0) {
        if (strcmp(name, "PlaybackStatus") == 0) variant_string(b, shown.playing ? "Playing" : "Paused");
        else if (strcmp(name, "Rate") == 0) variant_double(b, 1);
        else if (strcmp(name, "MinimumRate") == 0) variant_double(b, 1);
        else if (strcmp(name, "MaximumRate") == 0) variant_double(b, 1);
        else if (strcmp(name, "Volume") == 0) variant_double(b, shown.volume);
        else if (strcmp(name, "Position") == 0) { put_signature(b, "x"); put_u64(b, 0); }
        else if (strcmp(name, "Metadata") == 0) put_metadata(b);
        else if (strcmp(name, "CanGoNext") == 0) variant_bool(b, false);
        else if (strcmp(name, "CanGoPrevious") == 0) variant_bool(b, false);
        else if (strcmp(name, "CanPlay") == 0) variant_bool(b, true);
        else if (strcmp(name, "CanPause") == 0) variant_bool(b, true);
        else if (strcmp(name, "CanSeek") == 0) variant_bool(b, false);
        else if (strcmp(name, "CanControl") == 0) variant_bool(b, true);
        else return false;
        return true;
    }
    return false;
}

static const char *const root_properties[] = {
    "CanQuit", "CanRaise", "HasTrackList", "Identity", "SupportedUriSchemes", "SupportedMimeTypes", NULL};
static const char *const player_properties[] = {
    "PlaybackStatus", "Rate", "MinimumRate", "MaximumRate", "Volume", "Position", "Metadata",
    "CanGoNext", "CanGoPrevious", "CanPlay", "CanPause", "CanSeek", "CanControl", NULL};

static void put_properties(buf *b, const char *iface, const char *const *names) {
    array a = array_begin(b, 8);
    for (int i = 0; names[i]; i++) {
        dict_key(b, names[i]);
        put_property(b, iface, names[i]);
    }
    array_end(b, a);
}

static const char introspection[] =
    "<!DOCTYPE node PUBLIC \"-//freedesktop//DTD D-BUS Object Introspection 1.0//EN\" "
    "\"http://www.freedesktop.org/standards/dbus/1.0/introspect.dtd\">\n"
    "<node>"
    "<interface name=\"org.freedesktop.DBus.Introspectable\"><method name=\"Introspect\">"
    "<arg name=\"xml\" type=\"s\" direction=\"out\"/></method></interface>"
    "<interface name=\"org.freedesktop.DBus.Peer\"><method name=\"Ping\"/></interface>"
    "<interface name=\"org.freedesktop.DBus.Properties\">"
    "<method name=\"Get\"><arg type=\"s\" direction=\"in\"/><arg type=\"s\" direction=\"in\"/>"
    "<arg type=\"v\" direction=\"out\"/></method>"
    "<method name=\"GetAll\"><arg type=\"s\" direction=\"in\"/><arg type=\"a{sv}\" direction=\"out\"/></method>"
    "<method name=\"Set\"><arg type=\"s\" direction=\"in\"/><arg type=\"s\" direction=\"in\"/>"
    "<arg type=\"v\" direction=\"in\"/></method>"
    "<signal name=\"PropertiesChanged\"><arg type=\"s\"/><arg type=\"a{sv}\"/><arg type=\"as\"/></signal>"
    "</interface>"
    "<interface name=\"org.mpris.MediaPlayer2\"><method name=\"Raise\"/><method name=\"Quit\"/>"
    "<property name=\"CanQuit\" type=\"b\" access=\"read\"/><property name=\"CanRaise\" type=\"b\" access=\"read\"/>"
    "<property name=\"HasTrackList\" type=\"b\" access=\"read\"/><property name=\"Identity\" type=\"s\" access=\"read\"/>"
    "<property name=\"SupportedUriSchemes\" type=\"as\" access=\"read\"/>"
    "<property name=\"SupportedMimeTypes\" type=\"as\" access=\"read\"/></interface>"
    "<interface name=\"org.mpris.MediaPlayer2.Player\">"
    "<method name=\"Next\"/><method name=\"Previous\"/><method name=\"Pause\"/><method name=\"PlayPause\"/>"
    "<method name=\"Stop\"/><method name=\"Play\"/>"
    "<method name=\"Seek\"><arg type=\"x\" direction=\"in\"/></method>"
    "<method name=\"SetPosition\"><arg type=\"o\" direction=\"in\"/><arg type=\"x\" direction=\"in\"/></method>"
    "<method name=\"OpenUri\"><arg type=\"s\" direction=\"in\"/></method>"
    "<signal name=\"Seeked\"><arg type=\"x\"/></signal>"
    "<property name=\"PlaybackStatus\" type=\"s\" access=\"read\"/>"
    "<property name=\"Rate\" type=\"d\" access=\"readwrite\"/>"
    "<property name=\"Metadata\" type=\"a{sv}\" access=\"read\"/>"
    "<property name=\"Volume\" type=\"d\" access=\"readwrite\"/>"
    "<property name=\"Position\" type=\"x\" access=\"read\"/>"
    "<property name=\"MinimumRate\" type=\"d\" access=\"read\"/>"
    "<property name=\"MaximumRate\" type=\"d\" access=\"read\"/>"
    "<property name=\"CanGoNext\" type=\"b\" access=\"read\"/>"
    "<property name=\"CanGoPrevious\" type=\"b\" access=\"read\"/>"
    "<property name=\"CanPlay\" type=\"b\" access=\"read\"/>"
    "<property name=\"CanPause\" type=\"b\" access=\"read\"/>"
    "<property name=\"CanSeek\" type=\"b\" access=\"read\"/>"
    "<property name=\"CanControl\" type=\"b\" access=\"read\"/>"
    "</interface></node>";

static void reply(const message *m, const char *signature, const buf *body) {
    if (m->flags & NO_REPLY_EXPECTED) return;
    send_message(METHOD_RETURN, NO_REPLY_EXPECTED, NULL, NULL, NULL, m->sender, m->serial, NULL, signature, body);
}

static void reply_error(const message *m, const char *name, const char *text) {
    if (m->flags & NO_REPLY_EXPECTED) return;
    buf b = {.n = 0};
    put_string(&b, text);
    send_message(ERROR, NO_REPLY_EXPECTED, NULL, NULL, NULL, m->sender, m->serial, name, "s", &b);
}

static bool is(const char *a, const char *b) { return a && strcmp(a, b) == 0; }

static void handle_call(message *m) {
    if (!m->member) return;
    const char *iface = m->iface ? m->iface : "";
    bool on_player = is(m->path, OBJECT_PATH);

    if (is(iface, "org.freedesktop.DBus.Peer") || (!m->iface && is(m->member, "Ping"))) {
        if (is(m->member, "Ping")) { reply(m, NULL, NULL); return; }
    }
    if (on_player && (is(iface, "org.freedesktop.DBus.Introspectable") || !m->iface) && is(m->member, "Introspect")) {
        buf b = {.n = 0};
        put_string(&b, introspection);
        reply(m, "s", &b);
        return;
    }
    if (on_player && is(iface, PROPS_IFACE)) {
        if (is(m->member, "Get") && is(m->signature, "ss")) {
            const char *of = r_string(&m->body);
            const char *name = r_string(&m->body);
            buf b = {.n = 0};
            if (!m->body.bad && put_property(&b, of, name)) reply(m, "v", &b);
            else reply_error(m, "org.freedesktop.DBus.Error.UnknownProperty", "no such property");
            return;
        }
        if (is(m->member, "GetAll") && is(m->signature, "s")) {
            const char *of = r_string(&m->body);
            buf b = {.n = 0};
            if (is(of, ROOT_IFACE)) put_properties(&b, of, root_properties);
            else if (is(of, PLAYER_IFACE)) put_properties(&b, of, player_properties);
            else { array a = array_begin(&b, 8); array_end(&b, a); }
            reply(m, "a{sv}", &b);
            return;
        }
        if (is(m->member, "Set") && is(m->signature, "ssv")) {
            const char *of = r_string(&m->body);
            const char *name = r_string(&m->body);
            const char *type = r_signature(&m->body);
            if (!m->body.bad && is(of, PLAYER_IFACE) && is(name, "Volume") && is(type, "d")) {
                double value = r_double(&m->body);
                if (!m->body.bad && value == value) {
                    mpris_request("volume", value);
                    reply(m, NULL, NULL);
                    return;
                }
            }
            if (!m->body.bad && is(of, PLAYER_IFACE) && is(name, "Rate") && is(type, "d")) { reply(m, NULL, NULL); return; }
            reply_error(m, "org.freedesktop.DBus.Error.PropertyReadOnly", "read-only property");
            return;
        }
    }
    if (on_player && is(iface, PLAYER_IFACE)) {
        bool no_arguments = m->signature[0] == 0;
        const char *action = !no_arguments ? NULL : is(m->member, "Play") ? "play"
            : is(m->member, "Pause") || is(m->member, "Stop") ? "pause"
            : is(m->member, "PlayPause") ? "toggle" : NULL;
        if (action) mpris_request(action, 0);
        if (action || (no_arguments && (is(m->member, "Next") || is(m->member, "Previous")))
            || (is(m->member, "Seek") && is(m->signature, "x"))
            || (is(m->member, "SetPosition") && is(m->signature, "ox"))
            || (is(m->member, "OpenUri") && is(m->signature, "s"))) {
            reply(m, NULL, NULL);
            return;
        }
        if (is(m->member, "Play") || is(m->member, "Pause") || is(m->member, "PlayPause") || is(m->member, "Stop")
            || is(m->member, "Next") || is(m->member, "Previous") || is(m->member, "Seek")
            || is(m->member, "SetPosition") || is(m->member, "OpenUri")) {
            reply_error(m, "org.freedesktop.DBus.Error.InvalidArgs", "invalid arguments");
            return;
        }
    }
    if (on_player && is(iface, ROOT_IFACE) && (is(m->member, "Raise") || is(m->member, "Quit"))) {
        if (m->signature[0]) { reply_error(m, "org.freedesktop.DBus.Error.InvalidArgs", "invalid arguments"); return; }
        if (is(m->member, "Raise")) mpris_request("raise", 0);
        reply(m, NULL, NULL);
        return;
    }
    reply_error(m, "org.freedesktop.DBus.Error.UnknownMethod", "unknown method");
}

/* Splits the received bytes into messages and answers the calls among them. */
static uint32_t u32_at(const unsigned char *d, bool big) {
    return big ? (uint32_t)d[0] << 24 | (uint32_t)d[1] << 16 | (uint32_t)d[2] << 8 | d[3]
               : (uint32_t)d[0] | (uint32_t)d[1] << 8 | (uint32_t)d[2] << 16 | (uint32_t)d[3] << 24;
}

static bool drain_input(void) {
    size_t at = 0;
    for (;;) {
        size_t left = in.length - at;
        if (skipping > 0) {
            size_t drop = skipping < left ? (size_t)skipping : left;
            at += drop;
            skipping -= drop;
            if (skipping > 0) break;
            continue;
        }
        if (left < 16) break;
        const unsigned char *d = in.data + at;
        if (d[0] != 'l' && d[0] != 'B') return false; /* not D-Bus: the stream is lost */
        bool big = d[0] == 'B';
        uint32_t body_length = u32_at(d + 4, big);
        uint32_t fields_length = u32_at(d + 12, big);
        uint64_t fields_end = 16 + (uint64_t)fields_length;
        uint64_t body_at = (fields_end + 7) / 8 * 8;
        uint64_t total = body_at + body_length;
        /* What we can't read (big-endian, a few peers send it) or won't hold
         * (over 1 MiB, nothing a player needs) is skipped, unanswered. */
        if (big || total > MAX_MESSAGE) {
            skipping = total;
            continue;
        }
        if (left < total) break;
        message m;
        if (parse_header(d, (size_t)total, (size_t)fields_end, (size_t)body_at, &m) && m.type == METHOD_CALL)
            handle_call(&m);
        at += (size_t)total;
    }
    memmove(in.data, in.data + at, in.length - at);
    in.length -= at;
    return true;
}

/* --- connecting --------------------------------------------------------- */

/* The session bus's first unix address, from DBUS_SESSION_BUS_ADDRESS or the
 * usual $XDG_RUNTIME_DIR/bus. */
static bool bus_address(struct sockaddr_un *address, socklen_t *length) {
    memset(address, 0, sizeof *address);
    address->sun_family = AF_UNIX;
    const char *env = getenv("DBUS_SESSION_BUS_ADDRESS");
    char fallback[sizeof address->sun_path + 16];
    if (!env || !env[0]) {
        const char *runtime = getenv("XDG_RUNTIME_DIR");
        if (!runtime) return false;
        snprintf(fallback, sizeof fallback, "unix:path=%s/bus", runtime);
        env = fallback;
    }
    for (const char *entry = env; entry && *entry; ) {
        const char *end = strchr(entry, ';');
        size_t entry_length = end ? (size_t)(end - entry) : strlen(entry);
        if (strncmp(entry, "unix:", 5) == 0) {
            const char *keys = entry + 5;
            const char *stop = entry + entry_length;
            bool abstract = false;
            const char *value = NULL;
            for (const char *k = keys; k < stop; ) {
                const char *comma = memchr(k, ',', (size_t)(stop - k));
                if (!comma) comma = stop;
                if (strncmp(k, "path=", 5) == 0) value = k + 5;
                else if (strncmp(k, "abstract=", 9) == 0) { value = k + 9; abstract = true; }
                if (value) {
                    /* Unescape %XX into the socket path. */
                    size_t n = abstract ? 1 : 0;
                    for (const char *c = value; c < comma && n < sizeof address->sun_path - 1; c++) {
                        if (*c == '%' && comma - c > 2) {
                            char hex[3] = {c[1], c[2], 0};
                            address->sun_path[n++] = (char)strtol(hex, NULL, 16);
                            c += 2;
                        } else {
                            address->sun_path[n++] = *c;
                        }
                    }
                    *length = (socklen_t)(offsetof(struct sockaddr_un, sun_path) + n + (abstract ? 0 : 1));
                    return true;
                }
                k = comma + 1;
            }
        }
        entry = end ? end + 1 : NULL;
    }
    return false;
}

/* The whole handshake shares one deadline, so a bus that stalls or babbles
 * costs the engine a second at most, never its audio or its quit. */
static struct timespec handshake_deadline;

static int ms_left(void) {
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    long ms = (handshake_deadline.tv_sec - now.tv_sec) * 1000L + (handshake_deadline.tv_nsec - now.tv_nsec) / 1000000L;
    return ms > 0 ? (int)ms : 0;
}

static bool read_line(int fd, char *line, size_t size) {
    size_t n = 0, seen = 0;
    while (n < size - 1 && seen++ < size) {
        struct pollfd p = {fd, POLLIN, 0};
        int wait = ms_left();
        if (wait == 0 || poll(&p, 1, wait) <= 0) return false;
        char c;
        ssize_t got = read(fd, &c, 1);
        if (got < 0 && (errno == EINTR || errno == EAGAIN)) continue;
        if (got <= 0) return false;
        if (c == '\n') { line[n] = 0; return true; }
        if (c != '\r') line[n++] = c;
    }
    return false;
}

static bool write_all(int fd, const char *s, size_t n) {
    while (n > 0) {
        struct pollfd p = {fd, POLLOUT, 0};
        int wait = ms_left();
        if (wait == 0 || poll(&p, 1, wait) <= 0) return false;
        ssize_t sent = send(fd, s, n, MSG_NOSIGNAL);
        if (sent < 0 && (errno == EINTR || errno == EAGAIN)) continue;
        if (sent <= 0) return false;
        s += sent;
        n -= (size_t)sent;
    }
    return true;
}

bool mpris_open(void) {
    struct sockaddr_un address;
    socklen_t length;
    if (bus >= 0 || !bus_address(&address, &length)) return false;
    int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
    if (fd < 0) return false;
    clock_gettime(CLOCK_MONOTONIC, &handshake_deadline);
    handshake_deadline.tv_sec += 1;
    if (connect(fd, (struct sockaddr *)&address, length) != 0) {
        struct pollfd p = {fd, POLLOUT, 0};
        int error = 0;
        socklen_t error_length = sizeof error;
        if ((errno != EINPROGRESS && errno != EAGAIN) || poll(&p, 1, ms_left()) <= 0
            || getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &error_length) != 0 || error != 0) {
            close(fd);
            return false;
        }
    }

    /* SASL EXTERNAL: our uid, in hex of its decimal digits. */
    char uid[32], auth[128], line[256];
    snprintf(uid, sizeof uid, "%u", (unsigned)getuid());
    int n = snprintf(auth, sizeof auth, "AUTH EXTERNAL ");
    for (const char *c = uid; *c; c++) n += snprintf(auth + n, sizeof auth - (size_t)n, "%02x", (unsigned char)*c);
    n += snprintf(auth + n, sizeof auth - (size_t)n, "\r\n");
    if (!write_all(fd, "", 1) || !write_all(fd, auth, (size_t)n) || !read_line(fd, line, sizeof line)
        || strncmp(line, "OK ", 3) != 0 || !write_all(fd, "BEGIN\r\n", 7)) {
        close(fd);
        return false;
    }
    bus = fd;
    in.length = out.length = 0;
    skipping = 0;

    send_message(METHOD_CALL, 0, "/org/freedesktop/DBus", "org.freedesktop.DBus", "Hello",
                 "org.freedesktop.DBus", 0, NULL, NULL, NULL);
    /* Replace a previous engine's claim (a shell restarting) and let the next
     * one replace ours. Never queue: a displaced engine must not get the name
     * back later, when it may have stopped answering. */
    buf b = {.n = 0};
    put_string(&b, BUS_NAME);
    put_u32(&b, 1 | 2 | 4); /* ALLOW_REPLACEMENT | REPLACE_EXISTING | DO_NOT_QUEUE */
    send_message(METHOD_CALL, NO_REPLY_EXPECTED, "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName",
                 "org.freedesktop.DBus", 0, NULL, "su", &b);
    flush();
    return bus >= 0;
}

int mpris_fd(void) { return bus; }

bool mpris_wants_write(void) { return bus >= 0 && out.length > 0; }

bool mpris_service(bool readable, bool writable) {
    if (bus < 0) return false;
    if (readable) {
        /* A bounded share per wakeup, so a busy bus never holds up the audio. */
        for (int round = 0; round < 8; round++) {
            if (in.capacity - in.length < 4096) {
                size_t capacity = in.capacity ? in.capacity * 2 : 16384;
                if (capacity > 2 * MAX_MESSAGE + 65536) goto lost;
                unsigned char *grown = realloc(in.data, capacity);
                if (!grown) goto lost;
                in.data = grown;
                in.capacity = capacity;
            }
            ssize_t got = recv(bus, in.data + in.length, in.capacity - in.length, 0);
            if (got < 0 && errno == EINTR) continue;
            if (got < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) break;
            if (got <= 0) goto lost;
            in.length += (size_t)got;
            if (!drain_input()) goto lost;
        }
    }
    (void)writable;
    flush();
    return bus >= 0;
lost:
    close(bus);
    bus = -1;
    in.length = out.length = 0;
    return false;
}

/* D-Bus drops a peer that sends invalid UTF-8: keep whole valid sequences
 * (no control characters, overlongs or surrogates), '?' for anything else. */
static size_t utf8_clean(const char *text, char *out_text, size_t size) {
    const unsigned char *s = (const unsigned char *)text;
    size_t n = 0;
    while (*s && n < size - 1) {
        size_t length = *s < 0x80 ? 1 : (*s >> 5) == 0x6 ? 2 : (*s >> 4) == 0xe ? 3 : (*s >> 3) == 0x1e ? 4 : 0;
        bool valid = length > 0 && !(length == 1 && *s < 0x20);
        uint32_t code = length == 1 ? *s : length == 2 ? (*s & 0x1fu) : length == 3 ? (*s & 0x0fu) : (*s & 0x07u);
        for (size_t i = 1; valid && i < length; i++) {
            if ((s[i] & 0xc0) != 0x80) valid = false;
            else code = code << 6 | (s[i] & 0x3fu);
        }
        if (valid && ((length == 2 && code < 0x80) || (length == 3 && code < 0x800) || (length == 4 && code < 0x10000)
                      || code > 0x10ffff || (code >= 0xd800 && code <= 0xdfff) || code == 0x7f)) valid = false;
        if (!valid) {
            out_text[n++] = '?';
            s++;
            continue;
        }
        if (n + length > size - 1) break; /* never cut a character in half */
        memcpy(out_text + n, s, length);
        n += length;
        s += length;
    }
    out_text[n] = 0;
    return n;
}

void mpris_publish(bool playing, double volume, const char *title) {
    char clean[sizeof shown.title];
    size_t n = utf8_clean(title ? title : "", clean, sizeof clean);

    bool status_changed = !shown.known || shown.playing != playing;
    bool volume_changed = !shown.known || shown.volume != volume;
    bool title_changed = !shown.known || strcmp(shown.title, clean) != 0;
    shown.playing = playing;
    shown.volume = volume;
    memcpy(shown.title, clean, n + 1);
    shown.known = true;
    if (bus < 0 || !(status_changed || volume_changed || title_changed)) return;

    buf b = {.n = 0};
    put_string(&b, PLAYER_IFACE);
    array changed = array_begin(&b, 8);
    if (status_changed) { dict_key(&b, "PlaybackStatus"); put_property(&b, PLAYER_IFACE, "PlaybackStatus"); }
    if (volume_changed) { dict_key(&b, "Volume"); put_property(&b, PLAYER_IFACE, "Volume"); }
    if (title_changed) { dict_key(&b, "Metadata"); put_property(&b, PLAYER_IFACE, "Metadata"); }
    array_end(&b, changed);
    array invalidated = array_begin(&b, 4);
    array_end(&b, invalidated);
    send_message(SIGNAL, NO_REPLY_EXPECTED, OBJECT_PATH, PROPS_IFACE, "PropertiesChanged",
                 NULL, 0, NULL, "sa{sv}as", &b);
    flush();
}
