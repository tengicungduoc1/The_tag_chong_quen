#include <assert.h>
#include "../src/group.h"
static void fresh_movement_starts_alarm(void){
 cq_group low,high;
 assert(cq_init(&low,0,7)); assert(cq_init(&high,1,7));
 for(int w=0;w<3;w++){cq_window(&low,7,0,true);cq_window(&high,7,0,true);}
 for(int w=0;w<2;w++){cq_window(&low,3,1,true);cq_window(&high,3,1,true);}
 cq_window(&low,3,0,true);cq_window(&high,3,0,true);
 assert(low.missing==4 && !cq_ring(&low) && !cq_ring(&high));
 cq_window(&low,3,2,true);cq_window(&high,3,2,true);
 assert(!cq_ring(&low) && cq_ring(&high));
 // A newly moving lower slot cannot steal a live representative's alarm.
 cq_window(&low,3,1,true);cq_window(&high,3,1,true);
 assert(!cq_ring(&low) && cq_ring(&high));
 for(int w=0;w<2;w++){cq_window(&low,1,1,true);assert(!cq_ring(&low));}
 cq_window(&low,1,0,true);
 assert(!cq_ring(&low)); // No handover based on movement from earlier windows.
 cq_window(&low,1,1,true);
 assert(cq_ring(&low));
}

static void interrupted_scans_break_evidence(void){
 cq_group a; assert(cq_init(&a,0,7));
 for(int w=0;w<3;w++) cq_window(&a,7,0,true);
 for(int w=0;w<2;w++) cq_window(&a,3,3,true);
 cq_window(&a,0,0,false);
 cq_window(&a,3,3,true);
 assert(!a.missing && !cq_ring(&a));
 for(int w=0;w<2;w++) cq_window(&a,3,3,true);
 assert(a.missing==4 && cq_ring(&a));
 cq_window(&a,0,0,false);
 assert(!cq_ring(&a));
 cq_window(&a,3,3,true);
 assert(cq_ring(&a));
 cq_silence(&a,4);
 for(int w=0;w<2;w++) cq_window(&a,7,0,true);
 cq_window(&a,0,0,false);
 cq_window(&a,7,0,true);
 assert(a.muted && !cq_ring(&a));
}

static void delayed_peer_views_do_not_create_two_representatives(void){
 cq_group a,b;
 assert(cq_init(&a,0,7)); assert(cq_init(&b,1,7));
 for(int i=0;i<3;i++){
  cq_window_peers(&a,7,0,true,2,(uint16_t[16]){0});
  cq_window_peers(&b,7,0,true,1,(uint16_t[16]){0});
 }
 for(int i=0;i<6;i++){
  // The report available in this window was sent before the last window finished.
  uint16_t previous[16]={a.missing,b.missing};
  cq_window_peers(&a,3,3,true,2,previous);
  cq_window_peers(&b,3,3,true,1,previous);
  assert(!(cq_ring(&a) && cq_ring(&b)));
 }
 assert(cq_ring(&a) && !cq_ring(&b));
}

static void overlapping_separation_still_has_one_moving_representative(void){
 cq_group low,high;
 assert(cq_init(&low,0,15)); assert(cq_init(&high,1,15));
 for(int i=0;i<3;i++) {cq_window(&low,15,0,true); cq_window(&high,15,0,true);}
 for(int i=0;i<8;i++) {
  // Both still hear each other and are missing D; only the lower slot hears C.
  uint16_t before[16]={low.missing,high.missing};
  cq_window_peers(&low,7,3,true,2,before);
  cq_window_peers(&high,3,3,true,1,before);
  assert(!(cq_ring(&low) && cq_ring(&high)));
 }
 assert(cq_ring(&low) && !cq_ring(&high));
}

static void asymmetric_peer_needs_incident_evidence(void){
 cq_group high; assert(cq_init(&high,1,7));
 for(int i=0;i<3;i++) cq_window(&high,7,0,true);
 // Both moving, but slot 0 still hears slot 2 and cannot sound this alarm.
 uint16_t peer_missing[16]={0};
 for(int i=0;i<5;i++){
  cq_window_peers(&high,3,3,true,1,peer_missing);
  assert(!cq_ring(&high));
 }
 cq_window_peers(&high,3,3,true,1,peer_missing);
 assert(cq_ring(&high));

 assert(cq_init(&high,1,7));
 for(int i=0;i<3;i++) cq_window(&high,7,0,true);
 peer_missing[0]=4;
 for(int i=0;i<3;i++) cq_window_peers(&high,3,3,true,1,peer_missing);
 assert(!cq_ring(&high));
 peer_missing[0]=0;
 for(int i=0;i<2;i++){
  cq_window_peers(&high,3,3,true,1,peer_missing);
  assert(!cq_ring(&high));
 }
 cq_window_peers(&high,3,3,true,1,peer_missing);
 assert(cq_ring(&high));
}

static void returning_incumbents_merge_without_an_ordinary_candidate_stealing_lead(void){
 cq_group high;
 assert(cq_init(&high,1,7));
 for(int w=0;w<3;w++) cq_window(&high,7,0,true);
 for(int w=0;w<3;w++) cq_window(&high,2,2,true);
 assert(cq_ring(&high));
 cq_window_peers(&high,3,3,true,1,(uint16_t[16]){4});
 cq_group_incumbents(&high,0); // A merely moving peer cannot take over.
 assert(cq_ring(&high));
 cq_group_incumbents(&high,1); // Two leaders can meet again before seeing everyone.
 assert(high.representative==1 && !cq_ring(&high));
}

int main(void){
 returning_incumbents_merge_without_an_ordinary_candidate_stealing_lead();
 overlapping_separation_still_has_one_moving_representative();
 delayed_peer_views_do_not_create_two_representatives();
 asymmetric_peer_needs_incident_evidence();
 fresh_movement_starts_alarm();
 interrupted_scans_break_evidence();
 cq_group a,b,c; assert(cq_init(&a,0,7)); assert(cq_init(&b,1,7)); assert(cq_init(&c,2,7));
 for(int n=0;n<4;n++){cq_window(&a,7,3,true);cq_window(&b,7,3,true);cq_window(&c,7,3,true);}
 for(int n=0;n<10;n++){cq_window(&a,3,3,false);assert(!cq_ring(&a));}
 for(int n=0;n<4;n++){cq_window(&a,3,3,true);cq_window(&b,3,3,true);cq_window(&c,4,0,true);}
 assert(cq_ring(&a));assert(!cq_ring(&b));assert(!cq_ring(&c));assert(a.missing==4);
 cq_window(&b,2,2,true); assert(!cq_ring(&b)); // One missed frame from the current representative is not a handover.
 cq_window(&a,3,0,true); assert(cq_ring(&a)); // Stopping to look for the wallet does not dismiss the open alarm.
 cq_silence(&b,4); cq_silence(&a,b.muted); assert(!cq_ring(&a));
 cq_window(&a,7,3,true);cq_window(&a,3,3,true);assert(!cq_ring(&a));
 for(int n=0;n<4;n++){cq_window(&a,7,3,true);} assert(!a.muted&&!a.missing);
 for(int n=0;n<4;n++){cq_window(&a,1,1,true);} assert(cq_ring(&a));
 cq_group single; assert(!cq_init(&single,16,1)); assert(cq_init(&single,0,1)); cq_window(&single,1,1,true);assert(!cq_ring(&single));
 // Four tags, A/B stay in the room, C/D leave together. The button on D
 // (not the representative) dismisses this separation but not the next one.
 cq_group four[4];
 for(unsigned i=0;i<4;i++){assert(cq_init(&four[i],i,15));}
 for(int w=0;w<4;w++) for(int i=0;i<4;i++) cq_window(&four[i],15,0,true);
 for(int incident=0;incident<2;incident++){
  for(int w=0;w<4;w++) for(int i=0;i<4;i++) cq_window(&four[i],i<2?3:12,i<2?0:12,true);
  for(int i=0;i<4;i++){assert(cq_ring(&four[i])==(i==2));}
  cq_silence(&four[3],3); cq_silence(&four[2],four[3].muted);
  for(int i=0;i<4;i++){assert(!cq_ring(&four[i]));}
  if(incident==0){
   // D also disappears. C stays muted even if only A/B return.
   for(int w=0;w<3;w++) cq_window(&four[2],4,4,true);
   assert(four[2].missing==11 && !cq_ring(&four[2]));
   for(int w=0;w<3;w++) cq_window(&four[2],7,4,true);
   assert(four[2].missing==8 && !cq_ring(&four[2]));
   // Two full windows followed by a different loss are not a stable reunion.
   for(int w=0;w<2;w++) cq_window(&four[2],15,4,true);
   cq_window(&four[2],12,4,true);
   assert(!four[2].missing);
   for(int w=0;w<2;w++) cq_window(&four[2],12,4,true);
   assert(four[2].missing==3 && !cq_ring(&four[2]));
  }
  for(int w=0;w<4;w++) for(int i=0;i<4;i++) cq_window(&four[i],15,0,true);
 }
 return 0;
}
