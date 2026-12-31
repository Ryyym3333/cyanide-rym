//
//  dynamicislandglow.h
//  Cyanide-rym
//
//  Dynamic Island Glow: adds a colored glowing rim around the Dynamic Island.
//  The glow is a small overlay view installed into SpringBoard through
//  RemoteCall. Once applied it stays in SpringBoard (no hooks and no Cyanide
//  process needed) until it is turned off or SpringBoard restarts.
//

#ifndef dynamicislandglow_h
#define dynamicislandglow_h

#import <Foundation/Foundation.h>
#import <stdbool.h>

// Parse hexColor (#RGB, #RRGGBB or #RRGGBBAA), clamp width to 1..20 pt and
// intensity to 0..100%, and apply the rim/glow overlay. Needs an open
// SpringBoard session. Returns false when the Dynamic Island cannot be found.
bool dynamicislandglow_apply_in_session(NSString *hexColor,
                                        NSInteger width,
                                        NSInteger intensityPct,
                                        BOOL pulse);

// Removes the glow overlay, leaving the Dynamic Island itself untouched.
bool dynamicislandglow_stop_in_session(void);

// Nothing is cached in Cyanide: the overlay lives entirely in SpringBoard and
// is found again by its view tag.
void dynamicislandglow_forget_remote_state(void);

#endif /* dynamicislandglow_h */
