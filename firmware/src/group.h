#pragma once
#include <stdbool.h>
#include <stdint.h>
// Slots are assigned by a trusted group configuration (maximum 16 including self).
typedef struct {
 // A nonzero muted mask silences the whole local incident until stable reunion.
 uint16_t self, members, missing, muted, representative;
 uint8_t absent[16], present[16], stable, disagreement, election_wait;
 bool armed, fresh;
} cq_group;
bool cq_init(cq_group *g, unsigned slot, uint16_t members);
// One scan interval. An incomplete interval breaks consecutive evidence and pauses
// audio without forgetting the current incident or its mute. heard/moving must be fresh and authenticated.
void cq_window(cq_group *g, uint16_t heard, uint16_t moving, bool completed);
// Radio callers provide freshly authenticated peer views (one missing mask per slot).
// A remote representative must report an overlapping loss. Loss of a frame is
// not a contradiction; persistent conflicting views release that representative.
void cq_window_peers(cq_group *g, uint16_t heard, uint16_t moving, bool completed,
                     uint16_t peer_views, const uint16_t peer_missing[16]);
// Already-leading peers with an overlapping episode can converge when two clusters meet.
void cq_group_incumbents(cq_group *g, uint16_t incumbents);
// Call after physical short press or verified peer silence from the SAME incident.
// The caller verifies incident identity; missing is the locally observed mask.
void cq_silence(cq_group *g, uint16_t missing);
bool cq_ring(const cq_group *g);
