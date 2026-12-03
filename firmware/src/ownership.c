#include "ownership.h"
#include <string.h>

static bool matches(const cq_ownership *tag,const uint8_t *envelope,uint8_t kind){
 return envelope[0]==kind && !memcmp(envelope+1,tag->device,32) &&
        !memcmp(envelope+33,tag->stored.generation,4);
}
static bool same_payload(const uint8_t *a,const uint8_t *b){
 return !memcmp(a+1,b+1,CQ_PAYLOAD_SIZE-1);
}
void cq_ownership_reject(cq_ownership *tag){
 cq_confirm_reset(&tag->press);
 tag->work_pending=tag->arm_pending=tag->selected=false;
 tag->command=tag->received=tag->length=tag->offset=0;
 tag->status=CQ_CLAIM_REJECTED;
 memset(tag->input,0,sizeof tag->input);
 memset(tag->output,0,sizeof tag->output);
}
void cq_ownership_close(cq_ownership *tag){
 cq_ownership_reject(tag);
 tag->challenge_seen=false;
}
bool cq_ownership_restore(cq_ownership *tag,const uint8_t device[32],const cq_owner_record *record,bool trusted){
 memset(tag,0,sizeof *tag);
 cq_ownership_close(tag);
 tag->identity=device!=NULL;
 tag->trusted=trusted;
 if(device) memcpy(tag->device,device,32);
 if(!record) return false;
 tag->stored=*record;
 const uint8_t *gen=record->generation;
 if((gen[0]&0x80) || !(gen[0]|gen[1]|gen[2]|gen[3]) || record->state>CQ_OWNER_ACTIVE) return false;
 if(record->state>=CQ_OWNER_PENDING && (!device || !trusted || !matches(tag,record->ticket,3) ||
                                       !cq_ownership_verify(record->ticket))) return false;
 if(record->state==CQ_OWNER_ACTIVE && (!matches(tag,record->commit,5) ||
    !same_payload(record->ticket,record->commit) || !cq_ownership_verify(record->commit))) return false;
 return tag->healthy=true;
}
static bool save(cq_ownership *tag,const cq_owner_record *next){
 if(!cq_ownership_save(next)){tag->healthy=false;return false;}
 tag->stored=*next;
 return true;
}
bool cq_ownership_reset(cq_ownership *tag){
 cq_ownership_reject(tag);
 if(!tag->healthy || !tag->identity) return false;
 cq_owner_record next={0};
 memcpy(next.generation,tag->stored.generation,4);
 for(int i=3;i>=0;i--) if(++next.generation[i]) break;
 if(next.generation[0]&0x80) return false;
 return save(tag,&next);
}
static void result(cq_ownership *tag,uint8_t kind){
 memcpy(tag->output,tag->input,CQ_PAYLOAD_SIZE);
 tag->output[0]=kind;
 if(!cq_ownership_sign(tag->output)){cq_ownership_reject(tag);return;}
 tag->length=CQ_ENVELOPE_SIZE;
 tag->status=CQ_CLAIM_READY;
}
void cq_ownership_work(cq_ownership *tag){
 if(!tag->work_pending) return;
 tag->work_pending=false;
 const uint8_t *input=tag->input;
 uint8_t kind=tag->command, state=tag->stored.state;
 if(!tag->healthy || !tag->identity || !tag->trusted || !matches(tag,input,kind) ||
    !cq_ownership_verify(input)) goto reject;
 if(kind==1){
  if(state!=CQ_OWNER_UNCLAIMED) goto reject;
  tag->challenge_seen=tag->arm_pending=true;
 }else if(kind==3){
  if(state==CQ_OWNER_UNCLAIMED){
   cq_owner_record next=tag->stored;
   next.state=CQ_OWNER_PENDING;
   memcpy(next.ticket,input,CQ_ENVELOPE_SIZE);
   if(!save(tag,&next)) goto reject;
  }else if(!same_payload(tag->stored.ticket,input)) goto reject;
  result(tag,4);
 }else if(kind==5){
  if(state==CQ_OWNER_UNCLAIMED || !same_payload(tag->stored.ticket,input)) goto reject;
  if(state==CQ_OWNER_PENDING){
   cq_owner_record next=tag->stored;
   next.state=CQ_OWNER_ACTIVE;
   memcpy(next.commit,input,CQ_ENVELOPE_SIZE);
   if(!save(tag,&next)) goto reject;
  }
  result(tag,6);
 }
 return;
reject:
 cq_ownership_reject(tag);
}
bool cq_ownership_write(cq_ownership *tag,const uint8_t *frame,size_t size){
 if(!size || size>CQ_CLAIM_FRAME_SIZE) goto reject;
 uint8_t kind=frame[0];
 if(kind==8){
  if(size!=2 || (tag->status==CQ_CLAIM_READY ? frame[1]>=tag->length || frame[1]%17 : frame[1]!=0)) goto reject;
  tag->offset=frame[1];tag->selected=true;
  return true;
 }
 if(kind==0 && size==1){
  cq_ownership_reject(tag);
  if(tag->identity && tag->healthy && tag->trusted){
   memcpy(tag->output,tag->device,32);
   memcpy(tag->output+32,tag->stored.generation,4);
   tag->output[36]=tag->stored.state;
   tag->length=37;
   tag->status=CQ_CLAIM_READY;
  }
  return true;
 }
 if((kind!=1 && kind!=3 && kind!=5) || size<3) goto reject;
 if(frame[1]==0){
  cq_ownership_reject(tag);
  if(kind==1 && tag->challenge_seen) return false;
  tag->command=kind;
 }
 const size_t end=(size_t)frame[1]+size-2;
 if(kind!=tag->command || frame[1]!=tag->received || end>CQ_ENVELOPE_SIZE) goto reject;
 memcpy(tag->input+tag->received,frame+2,size-2);
 tag->received=end;
 if(end==CQ_ENVELOPE_SIZE){tag->work_pending=true;tag->status=CQ_CLAIM_WAITING;}
 return true;
reject:
 cq_ownership_reject(tag);
 return false;
}
size_t cq_ownership_read(const cq_ownership *tag,uint8_t out[CQ_CLAIM_FRAME_SIZE]){
 out[0]=tag->selected ? tag->status : CQ_CLAIM_REJECTED;
 out[1]=out[2]=0;
 if(out[0]!=CQ_CLAIM_READY) return 3;
 out[1]=tag->length;out[2]=tag->offset;
 size_t n=tag->length-tag->offset;
 if(n>17) n=17;
 memcpy(out+3,tag->output+tag->offset,n);
 return n+3;
}
void cq_ownership_sample(cq_ownership *tag,uint32_t now,bool down){
 if(tag->arm_pending){
  tag->arm_pending=false;
  (void)cq_confirm_read(&tag->press,now,down);
 }
 cq_confirm_sample(&tag->press,now,down);
 if(tag->press.state==CQ_PRESSED){cq_confirm_reset(&tag->press);result(tag,2);}
 else if(tag->press.state==CQ_EXPIRED){cq_confirm_reset(&tag->press);tag->status=CQ_CLAIM_EXPIRED;}
}
bool cq_ownership_led(const cq_ownership *tag){
 return tag->stored.state==CQ_OWNER_PENDING || (tag->stored.state==CQ_OWNER_ACTIVE && !tag->healthy) ||
        tag->press.state==CQ_WAITING;
}
