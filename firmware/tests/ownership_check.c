#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "ownership.h"
#include "claim3.h"

// The target supplies PSA and one NVS blob. Inject only those hardware boundaries.
static cq_owner_record flash={.generation={0,0,0,1}};
static uint8_t device[32]={0x42};
static bool fail_save;
static int saves, signs;

bool cq_ownership_verify(const uint8_t envelope[CQ_ENVELOPE_SIZE]){return envelope[101]==0x53;}
bool cq_ownership_sign(uint8_t envelope[CQ_ENVELOPE_SIZE]){signs++;envelope[101]=0x44;return true;}
bool cq_ownership_save(const cq_owner_record *record){
 if(fail_save) return false;
 flash=*record;saves++;return true;
}

static bool feed(cq_ownership *tag,uint8_t command,const uint8_t envelope[CQ_ENVELOPE_SIZE],uint32_t now,bool down){
 for(int offset=0;offset<CQ_ENVELOPE_SIZE;offset+=18){
  const int left=CQ_ENVELOPE_SIZE-offset;
  const int count=left<18?left:18;
  uint8_t frame[20]={command,(uint8_t)offset};
  memcpy(frame+2,envelope+offset,count);
  if(!cq_ownership_write(tag,frame,count+2)) return false;
 }
 cq_ownership_work(tag);
 cq_ownership_sample(tag,now,down);
 return true;
}

static size_t reply(cq_ownership *tag,uint8_t offset,uint8_t out[20]){
 const uint8_t select[]={8,offset};
 assert(cq_ownership_write(tag,select,sizeof select));
 return cq_ownership_read(tag,out);
}

static void expect_state(cq_ownership *tag,uint8_t state){
 uint8_t out[20];
 assert(reply(tag,0,out)==3 && out[0]==state && out[1]==0 && out[2]==0);
}

static void expect_envelope(cq_ownership *tag,const uint8_t *request,uint8_t kind){
 uint8_t out[20], result[CQ_ENVELOPE_SIZE];
 for(int offset=0;offset<CQ_ENVELOPE_SIZE;offset+=17){
  const int left=CQ_ENVELOPE_SIZE-offset;
  const int count=left<17?left:17;
  assert(reply(tag,offset,out)==(size_t)count+3);
  assert(out[0]==0 && out[1]==CQ_ENVELOPE_SIZE && out[2]==offset);
  memcpy(result+offset,out+3,count);
 }
 assert(result[0]==kind && result[101]==0x44 && !memcmp(result+1,request+1,100));
}

static bool sign3(uint8_t proof[CQ3_PROOF_SIZE]){signs++; memset(proof+CQ3_BODY_SIZE,0x44,64);return true;}

static void check_claim3(void){
 cq_claim3 c={0};
 uint8_t key[69]={4,9}, gen[4]={0,0,0,9}, out[20];
 memcpy(key+65,gen,4);
 uint8_t body[CQ3_BODY_SIZE]={'C','Q','3',1};
 const uint8_t hint[]={0}, select[]={8,0};
 memcpy(body+4,device,32);memcpy(body+36,gen,4); body[55]=body[56]=body[72]=1;
 assert(cq3_write(&c,hint,1,key));
 assert(cq3_write(&c,select,2,key));
 assert(cq3_read(&c,out)==20 && out[1]==69 && out[3]==4 && out[4]==9);
 assert(cq3_write(&c,hint,1,key));
 assert(!cq3_write(&c,(uint8_t[]){1,18,1},3,key));
 assert(!cq3_write(&c,hint,1,key));
 cq3_close(&c);
 assert(cq3_write(&c,hint,1,key));
 for(unsigned offset=0;offset<sizeof body;offset+=18){
  unsigned size=sizeof body-offset; if(size>18)size=18;
  uint8_t frame[20]={1,(uint8_t)offset};memcpy(frame+2,body+offset,size);
  assert(cq3_write(&c,frame,2+size,key));
 }
 const int prior=signs;
 cq3_sample(&c,100,true,device,gen,sign3); // Already held: release is not a new press.
 cq3_sample(&c,180,false,device,gen,sign3);cq3_sample(&c,202,false,device,gen,sign3);
 assert(signs==prior && c.press.state==CQ_WAITING);
 cq3_sample(&c,230,true,device,gen,sign3);cq3_sample(&c,252,true,device,gen,sign3);
 cq3_sample(&c,300,false,device,gen,sign3);cq3_sample(&c,322,false,device,gen,sign3);
 assert(signs==prior+1 && c.length==CQ3_PROOF_SIZE);
 assert(!memcmp(c.data,body,sizeof body) && c.data[sizeof body]==0x44);
 assert(!cq3_write(&c,(uint8_t[]){1,0,1},3,key));
 cq3_close(&c);
 assert(cq3_read(&c,out)==3 && out[0]==CQ_CLAIM_REJECTED);
}

int main(void){
 cq_ownership tag;
 uint8_t challenge[CQ_ENVELOPE_SIZE]={1}, ticket[CQ_ENVELOPE_SIZE], commit[CQ_ENVELOPE_SIZE], out[20];
 memcpy(challenge+1,device,sizeof device);challenge[36]=1;challenge[37]=0x12;challenge[53]=0x34;challenge[69]=0x56;challenge[101]=0x53;
 memcpy(ticket,challenge,sizeof ticket);ticket[0]=3;
 memcpy(commit,challenge,sizeof commit);commit[0]=5;
 assert(cq_ownership_restore(&tag,device,&flash,false));
 assert(feed(&tag,1,challenge,100,false));expect_state(&tag,3);
 assert(cq_ownership_restore(&tag,device,&flash,true));
 const uint8_t hint[]={0}, hole[]={1,18,1};
 assert(cq_ownership_write(&tag,hint,sizeof hint));
 assert(reply(&tag,0,out)==20 && out[0]==0 && out[1]==37 && out[3]==device[0]);
 assert(reply(&tag,34,out)==6 && out[4]==1 && out[5]==CQ_OWNER_UNCLAIMED);
 assert(!cq_ownership_write(&tag,hole,sizeof hole));expect_state(&tag,3);
 assert(feed(&tag,1,ticket,100,false));expect_state(&tag,3);
 challenge[101]=0;assert(feed(&tag,1,challenge,100,false));expect_state(&tag,3);challenge[101]=0x53;
 assert(feed(&tag,1,challenge,100,true));expect_state(&tag,1);
 cq_ownership_sample(&tag,200,true);cq_ownership_sample(&tag,260,false);cq_ownership_sample(&tag,281,false);
 expect_state(&tag,1);assert(signs==0); // Already held when challenge verified.
 cq_ownership_sample(&tag,25100,false);expect_state(&tag,2);
 cq_ownership_close(&tag);expect_state(&tag,3);
 assert(feed(&tag,1,challenge,26000,false));
 cq_ownership_sample(&tag,26030,false);cq_ownership_sample(&tag,26100,true);cq_ownership_sample(&tag,26121,true);
 cq_ownership_close(&tag);cq_ownership_sample(&tag,26200,false);expect_state(&tag,3);assert(signs==0);
 assert(feed(&tag,1,challenge,27000,false));
 cq_ownership_sample(&tag,27021,false);cq_ownership_sample(&tag,27100,true);cq_ownership_sample(&tag,27121,true);
 cq_ownership_sample(&tag,27200,false);cq_ownership_sample(&tag,27221,false);
 expect_envelope(&tag,challenge,2);assert(signs==1);
 assert(!feed(&tag,1,challenge,28000,false));expect_state(&tag,3);assert(signs==1);
 cq_ownership_close(&tag);
 assert(feed(&tag,5,commit,0,false));expect_state(&tag,3);assert(saves==0);
 fail_save=true;assert(feed(&tag,3,ticket,0,false));expect_state(&tag,3);assert(saves==0 && signs==1);
 assert(cq_ownership_restore(&tag,device,&flash,true));assert(tag.stored.state==CQ_OWNER_UNCLAIMED);
 fail_save=false;assert(feed(&tag,3,ticket,0,false));expect_envelope(&tag,ticket,4);
 assert(cq_ownership_led(&tag) && saves==1);
 assert(cq_ownership_restore(&tag,device,&flash,true));assert(cq_ownership_led(&tag));
 ticket[102]=0x99;assert(feed(&tag,3,ticket,0,false));expect_envelope(&tag,ticket,4);assert(saves==1);
 commit[69]^=1;assert(feed(&tag,5,commit,0,false));expect_state(&tag,3);commit[69]^=1;
 fail_save=true;assert(feed(&tag,5,commit,0,false));expect_state(&tag,3);assert(saves==1 && signs==3);
 assert(cq_ownership_restore(&tag,device,&flash,true));assert(cq_ownership_led(&tag));
 fail_save=false;assert(feed(&tag,5,commit,0,false));expect_envelope(&tag,commit,6);
 assert(!cq_ownership_led(&tag) && flash.state==CQ_OWNER_ACTIVE && saves==2);
 assert(cq_ownership_restore(&tag,device,&flash,true));assert(!cq_ownership_led(&tag));
 commit[102]=0x99;assert(feed(&tag,5,commit,0,false));expect_envelope(&tag,commit,6);assert(saves==2);
 fail_save=true;assert(!cq_ownership_reset(&tag) && flash.state==CQ_OWNER_ACTIVE);
 fail_save=false;assert(!cq_ownership_reset(&tag)); // Uncertain write requires a fresh durable read.
 assert(cq_ownership_restore(&tag,device,&flash,true));
 assert(cq_ownership_reset(&tag) && flash.generation[3]==2 && saves==3);
 assert(cq_ownership_restore(&tag,device,&flash,true));
 assert(feed(&tag,3,ticket,0,false));expect_state(&tag,3);assert(saves==3);
 cq_owner_record bad=flash;bad.generation[0]=0x80;assert(!cq_ownership_restore(&tag,device,&bad,true));
 bad=flash;bad.state=CQ_OWNER_ACTIVE;assert(!cq_ownership_restore(&tag,device,&bad,true));
 check_claim3();
 puts("PASS CQ2/CQ3 framing, physical proof, durable ownership, reset and replay");
 return 0;
}
