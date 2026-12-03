#include <assert.h>
#include <string.h>
#include "../src/confirm.h"

static void expect(cq_confirm *c, uint32_t now, bool down, const char *value){
 assert(strcmp(cq_confirm_read(c,now,down),value)==0);
}
static void press(cq_confirm *c, uint32_t start, uint32_t duration){
 cq_confirm_sample(c,start,true);
 cq_confirm_sample(c,start+20,true);
 cq_confirm_sample(c,start+duration,false);
}
static void hold_reset_requires_one_debounced_press(void){
 cq_button button;
 cq_button_start(&button,100,true);
 assert(cq_button_sample(&button,8101,true)==CQ_BUTTON_NONE); // Held at boot.
 assert(cq_button_sample(&button,8200,false)==CQ_BUTTON_NONE);
 assert(cq_button_sample(&button,8220,false)==CQ_BUTTON_NONE);
 assert(cq_button_sample(&button,8300,true)==CQ_BUTTON_NONE);
 assert(cq_button_sample(&button,8320,true)==CQ_BUTTON_NONE);
 assert(cq_button_sample(&button,16299,false)==CQ_BUTTON_NONE); // Contact bounce near threshold.
 assert(cq_button_sample(&button,16301,true)==CQ_BUTTON_RESET);
 assert(cq_button_sample(&button,18000,true)==CQ_BUTTON_NONE);
 assert(cq_button_sample(&button,18100,false)==CQ_BUTTON_NONE);
 assert(cq_button_sample(&button,18120,false)==CQ_BUTTON_NONE);
 assert(cq_button_sample(&button,18200,true)==CQ_BUTTON_NONE);
 assert(cq_button_sample(&button,18220,true)==CQ_BUTTON_NONE);
 assert(cq_button_sample(&button,18270,false)==CQ_BUTTON_NONE);
 assert(cq_button_sample(&button,18290,false)==CQ_BUTTON_SHORT);
 assert(cq_button_sample(&button,18310,false)==CQ_BUTTON_NONE);
}
static void only_pending_button_work_needs_polling(void){
 cq_button b;
 cq_button_start(&b,0,true);
 assert(!cq_button_needs_poll(&b)); // Held at boot must wait for a release, not reset.
 cq_button_sample(&b,100,false);
 assert(cq_button_needs_poll(&b)); // Debounce even without a second edge.
 cq_button_sample(&b,120,false);
 assert(!cq_button_needs_poll(&b));
 cq_button_sample(&b,200,true);
 cq_button_sample(&b,220,true);
 assert(cq_button_needs_poll(&b)); // Keep the long-press deadline.
 assert(cq_button_sample(&b,8200,true)==CQ_BUTTON_NONE); // Exactly 8 s is not a reset.
 assert(cq_button_sample(&b,8201,true)==CQ_BUTTON_RESET);
 assert(!cq_button_needs_poll(&b)); // A single held press cannot reset twice.
 cq_button_sample(&b,8210,false);
 assert(cq_button_needs_poll(&b));
 cq_button_sample(&b,8230,false);
 assert(!cq_button_needs_poll(&b));
}
int main(void){
 hold_reset_requires_one_debounced_press();
 only_pending_button_work_needs_polling();
 cq_confirm c={0};
 press(&c,10,60); // Button use before the first read has no effect.
 cq_confirm_sample(&c,90,false);
 expect(&c,100,false,"CQ1:waiting");
 expect(&c,25099,false,"CQ1:waiting");
 expect(&c,25100,false,"CQ1:expired");
 press(&c,25130,60);
 expect(&c,25220,false,"CQ1:expired");

 cq_confirm_reset(&c);
 expect(&c,30000,true,"CQ1:waiting"); // Already held when the window opens.
 cq_confirm_sample(&c,30060,false);
 expect(&c,30090,false,"CQ1:waiting");
 press(&c,30100,44);
 expect(&c,30174,false,"CQ1:waiting");
 press(&c,30200,1501);
 expect(&c,31731,false,"CQ1:waiting");
 press(&c,31800,45);
 cq_confirm_sample(&c,31850,true); // Release bounced; still waiting.
 expect(&c,31860,false,"CQ1:waiting");
 expect(&c,31880,false,"CQ1:pressed");
 expect(&c,60000,false,"CQ1:pressed");

 cq_confirm_reset(&c);
 expect(&c,70000,false,"CQ1:waiting"); // No pressed result leaks to the next connection.
 press(&c,94900,90);
 expect(&c,95010,false,"CQ1:expired"); // Release wasn't debounced before timeout.

 cq_confirm_reset(&c);
 expect(&c,100000,false,"CQ1:waiting");
 cq_confirm_sample(&c,100030,false);
 cq_confirm_sample(&c,100040,true);
 cq_confirm_sample(&c,100060,true);
 cq_confirm_reset(&c); // Disconnect while the button is held.
 cq_confirm_sample(&c,100100,false);
 expect(&c,100130,false,"CQ1:waiting");
 expect(&c,100160,false,"CQ1:waiting");

 cq_confirm_reset(&c);
 expect(&c,UINT32_MAX-50,false,"CQ1:waiting");
 cq_confirm_sample(&c,0,false);
 press(&c,10,1500);
 expect(&c,1530,false,"CQ1:pressed");
 return 0;
}
