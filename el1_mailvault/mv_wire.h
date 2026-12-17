#ifndef MV_WIRE_H
#define MV_WIRE_H

#include <stddef.h>
#include "lean/lean.h"
#include "ln_fb_core.h"

/* Direct LeanNative.Wire (MailVault v3 rev b1f974dc) -> JSON serializer */
int  mv_wire_to_json(b_lean_obj_arg wire, char * buf, int cap);
void mv_node_to_event(const ln_fb_node_t * node, lean_object ** out_path, lean_object ** out_ev);

#endif /* MV_WIRE_H */
