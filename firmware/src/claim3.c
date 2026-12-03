#include "claim3.h"
#include <string.h>

static bool populated(const uint8_t *p){
 uint8_t bits=0;
 for(unsigned i=0;i<16;i++) bits|=p[i];
 return bits!=0;
}

void cq3_close(cq_claim3 *c){
 memset(c,0,sizeof *c);
 c->status=CQ_CLAIM_REJECTED;
}

bool cq3_write(cq_claim3 *c,const uint8_t *frame,size_t size,const uint8_t public_hint[69]){
 if(!size || size>CQ_CLAIM_FRAME_SIZE) goto reject;
 if(frame[0]==8){
  if(size!=2 || (c->status==CQ_CLAIM_READY ? frame[1]>=c->length || frame[1]%17 : frame[1]!=0)) goto reject;
  c->offset=frame[1];c->selected=true;
  return true;
 }
 c->selected=false;
 if(c->attempted) goto reject;
 if(frame[0]==0 && size==1 && public_hint){
  cq3_close(c);
  memcpy(c->data,public_hint,69);
  c->length=69;c->status=CQ_CLAIM_READY;c->hint_read=true;
  return true;
 }
 if(frame[0]!=1 || size<3 || frame[1]!=c->received) goto reject;
 const size_t end=(size_t)c->received+size-2;
 if(end>CQ3_BODY_SIZE) goto reject;
 memcpy(c->data+c->received,frame+2,size-2);
 c->hint_read=true;c->received=end;c->length=0;c->status=CQ_CLAIM_WAITING;
 c->attempted=end==CQ3_BODY_SIZE;
 return true;
reject:
 cq3_close(c);c->attempted=true;return false;
}

size_t cq3_read(const cq_claim3 *c,uint8_t out[CQ_CLAIM_FRAME_SIZE]){
 out[0]=c->selected?c->status:CQ_CLAIM_REJECTED;
 out[1]=out[2]=0;
 if(out[0]!=CQ_CLAIM_READY) return 3;
 out[1]=c->length;out[2]=c->offset;
 size_t size=c->length-c->offset;
 if(size>17)size=17;
 memcpy(out+3,c->data+c->offset,size);
 return size+3;
}

void cq3_sample(cq_claim3 *c,uint32_t now,bool down,const uint8_t device[32],const uint8_t generation[4],
                bool (*commit_proof)(uint8_t proof[CQ3_PROOF_SIZE])){
 if(c->status!=CQ_CLAIM_WAITING || c->received!=CQ3_BODY_SIZE) return;
 if(c->press.state==CQ_IDLE){
  if(memcmp(c->data,"CQ3\x01",4) || memcmp(c->data+4,device,32) || memcmp(c->data+36,generation,4) ||
     !populated(c->data+40) || !populated(c->data+56) || !populated(c->data+72)){
   c->status=CQ_CLAIM_REJECTED;return;
  }
  (void)cq_confirm_read(&c->press,now,down);
 }
 cq_confirm_sample(&c->press,now,down);
 if(c->press.state==CQ_EXPIRED) c->status=CQ_CLAIM_EXPIRED;
 else if(c->press.state==CQ_PRESSED){
  c->status=commit_proof(c->data)?CQ_CLAIM_READY:CQ_CLAIM_REJECTED;
  if(c->status==CQ_CLAIM_READY)c->length=CQ3_PROOF_SIZE;
 }
}
