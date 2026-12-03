#include "group.h"
#include <string.h>
enum { WINDOWS = 3 };
bool cq_init(cq_group *g, unsigned slot, uint16_t members) {
 if (!g) return false;
 memset(g,0,sizeof *g);
 if(slot>=16 || !(members&(1u<<slot))) return false;
 g->self=(uint16_t)(1u<<slot);g->members=members;return true;
}
static void window(cq_group *g, uint16_t heard, uint16_t moving, bool completed,
                   uint16_t peer_views, const uint16_t peer_missing[16]){
 if(!g || !g->self) return;
 g->fresh=completed;
 if(!completed){
  g->stable=g->disagreement=g->election_wait=0;
  memset(g->absent,0,sizeof g->absent);
  memset(g->present,0,sizeof g->present);
  return;
 }
 heard=(heard | g->self)&g->members;
 if(heard!=g->members) g->stable=0;
 else if(g->stable<WINDOWS) g->stable++;
 if(!g->armed){
  if(g->stable>=WINDOWS) g->armed=true;
  return;
 }
 const uint16_t previous_missing=g->missing;
 for(unsigned i=0;i<16;i++){
  uint16_t bit=(uint16_t)(1u<<i);if(!(bit&g->members))continue;
  if(heard&bit){g->absent[i]=0;if(g->present[i]<WINDOWS)g->present[i]++;if(g->present[i]>=WINDOWS)g->missing &= (uint16_t)~bit;}
  else{g->present[i]=0;if(g->absent[i]<WINDOWS)g->absent[i]++;if(g->absent[i]>=WINDOWS)g->missing|=bit;}
 }
 if(g->stable>=WINDOWS){g->muted=0;g->representative=0;}
 g->representative &= (uint16_t)~g->missing;
 uint16_t eligible=peer_missing ? g->self : g->members;
 if(peer_missing){
  peer_views &= heard & (uint16_t)~g->self;
  for(unsigned i=0;i<16;i++){
   const uint16_t bit=(uint16_t)(1u<<i);
   // Peers can lose another tag at a different instant while still sharing this separation.
   if((peer_views&bit) && (peer_missing[i]&g->missing)) eligible|=bit;
  }
 }
 if(previous_missing!=g->missing) g->election_wait=0;
 // A missed frame is not proof that the current peer stopped participating.
 if(g->representative & peer_views & (uint16_t)~eligible){
  if(++g->disagreement>=WINDOWS){
   g->representative=0;
   g->disagreement=0;
   g->election_wait=WINDOWS; // Already waited for a matching view before replacing it.
  }
 }else g->disagreement=0;
 if(g->missing && !g->muted && !g->representative){
  const unsigned candidates=heard & moving & eligible & (uint16_t)~g->missing;
  // Give connected peers time to publish this separation before electing from stale views.
  if(peer_missing && (heard & moving & peer_views & (uint16_t)~eligible) && g->election_wait<WINDOWS){
   g->election_wait++;
   return;
  }
  g->representative=(uint16_t)(candidates & (0u-candidates)); // Lowest eligible moving slot.
 }
}
void cq_window(cq_group *g,uint16_t heard,uint16_t moving,bool completed){
 window(g,heard,moving,completed,0,NULL);
}
void cq_window_peers(cq_group *g,uint16_t heard,uint16_t moving,bool completed,
                     uint16_t peer_views,const uint16_t peer_missing[16]){
 static const uint16_t none[16]={0};
 window(g,heard,moving,completed,peer_missing ? peer_views : 0,peer_missing ? peer_missing : none);
}
void cq_group_incumbents(cq_group *g,uint16_t incumbents){
 if(!g->fresh || !g->representative || !g->missing) return;
 // The incumbent was authenticated in this window even if its return is still debouncing.
 unsigned candidates=g->representative|(incumbents & g->members);
 g->representative=(uint16_t)(candidates & (0u-candidates));
}
void cq_silence(cq_group *g,uint16_t missing){if(g && missing && missing==g->missing)g->muted=missing;}
bool cq_ring(const cq_group *g){
 return g && g->fresh && g->armed && g->missing && !g->muted && g->representative==g->self;
}
