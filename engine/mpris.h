/*
 * The engine as a media player on the session bus (MPRIS), so the media keys,
 * headset buttons, playerctl and Omarchy's media controls reach the noise as
 * they would any music player. A small D-Bus client of its own: the engine is
 * a static binary and links no D-Bus library.
 */
#ifndef NOIIISE_MPRIS_H
#define NOIIISE_MPRIS_H

#include <stdbool.h>

/* Connects and takes org.mpris.MediaPlayer2.noiiise. False (quietly) when
 * there is no session bus; the engine plays on without one. */
bool mpris_open(void);
/* The socket to poll, or -1. */
int mpris_fd(void);
/* Whether replies are waiting to be written (poll for POLLOUT too). */
bool mpris_wants_write(void);
/* Call when the socket polls readable or writable. False once the bus is
 * gone; the engine then carries on without it. */
bool mpris_service(bool readable, bool writable);
/* What players show. Announces whatever changed. */
void mpris_publish(bool playing, double volume, const char *title);

/* Implemented by the engine: a request from the bus. `action` is one of
 * play, pause, toggle, raise, volume (with `value`). */
void mpris_request(const char *action, double value);

#endif
