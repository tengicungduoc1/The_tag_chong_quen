#pragma once
#include <stdbool.h>
#include <stdint.h>

typedef enum { CQ_BUTTON_NONE, CQ_BUTTON_SHORT, CQ_BUTTON_RESET } cq_button_event;
typedef struct {
 uint32_t changed, pressed_at;
 bool raw_down, stable_down, tracking_press, held;
} cq_button;

static inline bool cq_button_needs_poll(const cq_button *b){
 return b->raw_down!=b->stable_down || b->tracking_press;
}

static inline void cq_button_start(cq_button *b,uint32_t now,bool down){
 // Require a stable release; a button already held is not a new press.
 *b=(cq_button){.changed=now,.raw_down=down,.stable_down=true};
}
static inline cq_button_event cq_button_sample(cq_button *b,uint32_t now,bool down){
 if(down!=b->raw_down){b->raw_down=down;b->changed=now;}
 if(down!=b->stable_down && now-b->changed>=20){
  b->stable_down=down;
  if(down){
   b->pressed_at=b->changed;
   b->tracking_press=true;
  }else{
   const uint32_t duration=b->changed-b->pressed_at;
   const bool tracked=b->tracking_press;
   b->tracking_press=b->held=false;
   if(tracked && duration>8000) return CQ_BUTTON_RESET;
   if(tracked && duration>=45 && duration<=1500) return CQ_BUTTON_SHORT;
  }
 }
 if(down && b->tracking_press && now-b->pressed_at>8000){
  b->tracking_press=false;
  b->held=true;
  return CQ_BUTTON_RESET;
 }
 return CQ_BUTTON_NONE;
}

typedef struct {
 enum { CQ_IDLE, CQ_WAITING, CQ_PRESSED, CQ_EXPIRED } state;
 uint32_t started;
 cq_button button;
} cq_confirm;

static inline void cq_confirm_reset(cq_confirm *c){*c=(cq_confirm){0};}
static inline void cq_confirm_sample(cq_confirm *c,uint32_t now,bool down){
 if(c->state!=CQ_WAITING) return;
 if(now-c->started>=25000){c->state=CQ_EXPIRED;return;}
 if(cq_button_sample(&c->button,now,down)==CQ_BUTTON_SHORT) c->state=CQ_PRESSED;
}
static inline const char *cq_confirm_read(cq_confirm *c,uint32_t now,bool down){
 if(c->state==CQ_IDLE){
  *c=(cq_confirm){.state=CQ_WAITING,.started=now};
  cq_button_start(&c->button,now,down);
 }
 cq_confirm_sample(c,now,down);
 if(c->state==CQ_PRESSED) return "CQ1:pressed";
 if(c->state==CQ_EXPIRED) return "CQ1:expired";
 return "CQ1:waiting";
}
