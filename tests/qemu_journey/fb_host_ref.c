/* Host ARM64 reference oracle for Test 7 bit-for-bit FramebufferShell parity. */
#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "ln_fb_core.h"
#include "SiloPhoneWire.h"

#define REF_STR_ARENA_CAP 65536

static uint64_t fnv1a64(const void *data, size_t len) {
    const uint8_t *p = (const uint8_t *)data;
    uint64_t h = 14695981039346656037ULL;
    for (size_t i = 0; i < len; i++) {
        h ^= (uint64_t)p[i];
        h *= 1099511628211ULL;
    }
    return h;
}

int main(void) {
    ln_fb_config_t cfg;
    ln_fb_default_config(&cfg);
    cfg.width_px = LN_SIM_FB_WIDTH_PX;
    cfg.height_px = LN_SIM_FB_HEIGHT_PX;
    cfg.scale = LN_SIM_FB_SCALE;
    cfg.safe_top_px = LN_SIM_FB_SAFE_TOP_PX;
    cfg.safe_bottom_px = LN_SIM_FB_SAFE_BOTTOM_PX;
    cfg.dark = LN_SIM_FB_DARK;
    cfg.text_scale = 1.0f;

    size_t npx = (size_t)cfg.width_px * (size_t)cfg.height_px;
    uint32_t *fb = (uint32_t *)calloc(npx, sizeof(uint32_t));
    uint16_t *owner = (uint16_t *)calloc(npx, sizeof(uint16_t));
    ln_fb_glyph_t *glyphs = (ln_fb_glyph_t *)calloc(LN_FB_MAX_GLYPHS, sizeof(ln_fb_glyph_t));
    ln_fb_node_t *nodes = (ln_fb_node_t *)calloc(LN_FB_MAX_NODES, sizeof(ln_fb_node_t));
    ln_fb_json_node_t *json_nodes = (ln_fb_json_node_t *)calloc(LN_FB_MAX_JSON_NODES, sizeof(ln_fb_json_node_t));
    char *str_arena = (char *)calloc(REF_STR_ARENA_CAP, 1);
    ln_ttf_scratch_t *ttf_scratch = (ln_ttf_scratch_t *)calloc(1, sizeof(ln_ttf_scratch_t));
    ln_fb_issue_t *issues = (ln_fb_issue_t *)calloc(LN_FB_MAX_ISSUES, sizeof(ln_fb_issue_t));
    if (!fb || !owner || !glyphs || !nodes || !json_nodes || !str_arena || !ttf_scratch || !issues) {
        fprintf(stderr, "fb_host_ref: out of memory\n");
        free(fb); free(owner); free(glyphs); free(nodes);
        free(json_nodes); free(str_arena); free(ttf_scratch); free(issues);
        return 1;
    }

    ln_fb_ctx_t ctx;
    if (ln_fb_init(&ctx, &cfg, fb, owner,
                   glyphs, LN_FB_MAX_GLYPHS,
                   nodes, LN_FB_MAX_NODES,
                   json_nodes, LN_FB_MAX_JSON_NODES,
                   str_arena, REF_STR_ARENA_CAP,
                   ttf_scratch) != 0) {
        fprintf(stderr, "fb_host_ref: ln_fb_init failed: %s\n", ctx.last_error);
        free(fb); free(owner); free(glyphs); free(nodes);
        free(json_nodes); free(str_arena); free(ttf_scratch); free(issues);
        return 1;
    }

    if (ln_fb_render_wire_json(&ctx, (const char *)kSiloPhoneSettingsWireBytes,
                               kSiloPhoneSettingsWireLen) != 0) {
        fprintf(stderr, "fb_host_ref: ln_fb_render_wire_json failed: %s\n", ctx.last_error);
        free(fb); free(owner); free(glyphs); free(nodes);
        free(json_nodes); free(str_arena); free(ttf_scratch); free(issues);
        return 1;
    }

    ln_fb_audit_rules_t rules;
    ln_fb_default_audit_rules(&ctx, &rules);
    rules.min_contrast_x10 = 45;
    int issue_cnt = ln_fb_audit_visual(&ctx, &rules, issues, LN_FB_MAX_ISSUES);
    if (issue_cnt != 0) {
        fprintf(stderr, "fb_host_ref: expected 0 audit issues, got %d\n", issue_cnt);
        for (int i = 0; i < issue_cnt && i < LN_FB_MAX_ISSUES; i++) {
            fprintf(stderr, "  [%s] %s: %s\n", issues[i].kind, issues[i].label, issues[i].detail);
        }
        free(fb); free(owner); free(glyphs); free(nodes);
        free(json_nodes); free(str_arena); free(ttf_scratch); free(issues);
        return 1;
    }

    int min_y = cfg.height_px;
    int target_idx = -1;
    for (int i = 0; i < ctx.node_count; i++) {
        const ln_fb_node_t *n = &ctx.nodes[i];
        if (!n->hidden && n->frame_px.h > 0 && n->frame_px.y < min_y) {
            min_y = n->frame_px.y;
        }
        if (n->is_interactive && strcmp(n->label, "Lockdown (Shield)") == 0) {
            target_idx = i;
        }
    }
    if (min_y < LN_SIM_FB_SAFE_TOP_PX) {
        fprintf(stderr, "fb_host_ref: min_y=%d intrudes into safe_top=%d\n",
                min_y, LN_SIM_FB_SAFE_TOP_PX);
        free(fb); free(owner); free(glyphs); free(nodes);
        free(json_nodes); free(str_arena); free(ttf_scratch); free(issues);
        return 1;
    }
    if (target_idx < 0) {
        fprintf(stderr, "fb_host_ref: interactive node 'Lockdown (Shield)' not found\n");
        free(fb); free(owner); free(glyphs); free(nodes);
        free(json_nodes); free(str_arena); free(ttf_scratch); free(issues);
        return 1;
    }
    const ln_fb_node_t *t = &ctx.nodes[target_idx];
    int cx = t->frame_px.x + t->frame_px.w / 2;
    int cy = t->frame_px.y + t->frame_px.h / 2;
    int hit = ln_fb_hit_test(&ctx, cx, cy);
    if (cy < LN_SIM_FB_SAFE_TOP_PX || hit != target_idx) {
        fprintf(stderr, "fb_host_ref: hit_test(%d,%d)=%d expected %d\n", cx, cy, hit, target_idx);
        free(fb); free(owner); free(glyphs); free(nodes);
        free(json_nodes); free(str_arena); free(ttf_scratch); free(issues);
        return 1;
    }

    uint64_t fb_hash = fnv1a64(fb, npx * sizeof(uint32_t));
    uint64_t owner_hash = fnv1a64(owner, npx * sizeof(uint16_t));

    printf("HOST_FB_HASH=0x%016" PRIx64 "\n", fb_hash);
    printf("HOST_OWNER_HASH=0x%016" PRIx64 "\n", owner_hash);
    printf("HOST_ISSUES=%d\n", issue_cnt);
    printf("HOST_NODES=%d\n", ctx.node_count);
    printf("HOST_GLYPHS=%d\n", ctx.glyph_count);
    printf("HOST_MIN_Y=%d\n", min_y);
    printf("HOST_HIT_LABEL=%s\n", t->label);

    free(fb); free(owner); free(glyphs); free(nodes);
    free(json_nodes); free(str_arena); free(ttf_scratch); free(issues);
    return 0;
}
