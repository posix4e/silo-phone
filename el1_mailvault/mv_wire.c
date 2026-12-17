/* Direct freestanding LeanNative.Wire (MailVault v3 rev b1f974dc) -> JSON serializer & Event builder.
 * Matches MailVault v3's Wire constructor tags (25=document, 26=empty, 27=disclosure, 28=stepper,
 * 29=identified, 30=decorated) and InputKind (5=email, 6=letter). */
#include "mv_wire.h"

struct ln_jbuf {
    char * buf;
    int    len;
    int    cap;
    int    overflow;
};

static int str_eq_c(const char * a, const char * b) {
    while (*a && *b) {
        if (*a != *b) return 0;
        a++; b++;
    }
    return *a == *b;
}

static void j_ch(struct ln_jbuf * j, char c) {
    if (j->len + 1 >= j->cap) {
        j->overflow = 1;
        return;
    }
    j->buf[j->len++] = c;
    j->buf[j->len] = '\0';
}

static void j_raw(struct ln_jbuf * j, const char * s) {
    while (*s && !j->overflow) j_ch(j, *s++);
}

static void j_qstr_bytes(struct ln_jbuf * j, const char * s, size_t nbytes) {
    j_ch(j, '"');
    for (size_t i = 0u; i < nbytes && !j->overflow; i++) {
        uint8_t c = (uint8_t)s[i];
        if (c == '"' || c == '\\') {
            j_ch(j, '\\');
            j_ch(j, (char)c);
        } else if (c == '\n') {
            j_raw(j, "\\n");
        } else if (c == '\r') {
            j_raw(j, "\\r");
        } else if (c == '\t') {
            j_raw(j, "\\t");
        } else if (c < 0x20u) {
            static const char hex[] = "0123456789abcdef";
            j_raw(j, "\\u00");
            j_ch(j, hex[(c >> 4) & 0xFu]);
            j_ch(j, hex[c & 0xFu]);
        } else {
            j_ch(j, (char)c);
        }
    }
    j_ch(j, '"');
}

static void j_lstr(struct ln_jbuf * j, b_lean_obj_arg s) {
    j_qstr_bytes(j, lean_string_cstr(s), lean_string_byte_size(s));
}

static void j_bool(struct ln_jbuf * j, uint8_t b) {
    j_raw(j, b ? "true" : "false");
}

static void j_u64(struct ln_jbuf * j, size_t v) {
    char tmp[24];
    int n = 0;
    if (v == 0u) { j_ch(j, '0'); return; }
    while (v > 0u && n < 24) { tmp[n++] = (char)('0' + (v % 10u)); v /= 10u; }
    while (n > 0) j_ch(j, tmp[--n]);
}

static const char * text_style_str(uint8_t s) {
    switch (s) {
        case 0: return "title";
        case 1: return "body";
        case 2: return "caption";
        case 3: return "largeTitle";
        case 4: return "title3";
        case 5: return "headline";
        case 6: return "subheadline";
        case 7: return "callout";
        case 8: return "footnote";
        case 9: return "caption2";
        default: return "body";
    }
}

static const char * tone_str(uint8_t t) {
    switch (t) {
        case 0: return "standard";
        case 1: return "secondary";
        case 2: return "tint";
        case 3: return "positive";
        case 4: return "negative";
        case 5: return "warning";
        default: return "standard";
    }
}

static const char * swipe_str(uint8_t s) {
    switch (s) {
        case 0: return "none";
        case 1: return "leading";
        case 2: return "trailing";
        default: return "none";
    }
}

static const char * placement_str(uint8_t p) {
    switch (p) {
        case 0: return "trailing";
        case 1: return "leading";
        case 2: return "cancel";
        case 3: return "confirm";
        case 4: return "bottom";
        default: return "trailing";
    }
}

static const char * sheet_size_str(uint8_t s) {
    return (s == 1u) ? "medium" : "large";
}

static const char * alert_style_str(uint8_t s) {
    return (s == 1u) ? "actionSheet" : "alert";
}

static const char * button_role_str(uint8_t r) {
    switch (r) {
        case 0: return "plain";
        case 1: return "primary";
        case 2: return "destructive";
        case 3: return "secondary";
        case 4: return "cancel";
        default: return "plain";
    }
}

static const char * input_kind_str(uint8_t k) {
    switch (k) {
        case 0: return "plain";
        case 1: return "secure";
        case 2: return "multiline";
        case 3: return "number";
        case 4: return "decimal";
        case 5: return "plain";     /* InputKind.email -> plain line input on ln_fb_core */
        case 6: return "multiline"; /* InputKind.letter -> multiline text area on ln_fb_core */
        default: return "plain";
    }
}

struct flat_decor {
    uint8_t has_decor;
    uint8_t tone;
    uint8_t mono;
    uint8_t badge;
    uint8_t centered;
    uint8_t chevron;
    uint8_t swipe;
    uint8_t selected;
    uint8_t menu;
    uint8_t selectable;
    lean_object * symbol;
    lean_object * key;
    lean_object * pointer;
};

static void decor_merge_into(struct flat_decor * out, lean_object * d) {
    lean_object * sym = lean_ctor_get(d, 0);
    lean_object * key = lean_ctor_get(d, 1);
    lean_object * ptr = lean_ctor_get(d, 2);
    uint8_t d_tone       = lean_ctor_get_uint8(d, sizeof(void *) * 3 + 0u);
    uint8_t d_mono       = lean_ctor_get_uint8(d, sizeof(void *) * 3 + 1u);
    uint8_t d_badge      = lean_ctor_get_uint8(d, sizeof(void *) * 3 + 2u);
    uint8_t d_centered   = lean_ctor_get_uint8(d, sizeof(void *) * 3 + 3u);
    uint8_t d_chevron    = lean_ctor_get_uint8(d, sizeof(void *) * 3 + 4u);
    uint8_t d_swipe      = lean_ctor_get_uint8(d, sizeof(void *) * 3 + 5u);
    uint8_t d_selected   = lean_ctor_get_uint8(d, sizeof(void *) * 3 + 6u);
    uint8_t d_menu       = lean_ctor_get_uint8(d, sizeof(void *) * 3 + 7u);
    uint8_t d_selectable = lean_ctor_get_uint8(d, sizeof(void *) * 3 + 8u);
    if (!out->has_decor) {
        out->has_decor  = 1u;
        out->tone       = d_tone;
        out->mono       = d_mono;
        out->badge      = d_badge;
        out->centered   = d_centered;
        out->chevron    = d_chevron;
        out->swipe      = d_swipe;
        out->selected   = d_selected;
        out->menu       = d_menu;
        out->selectable = d_selectable;
        out->symbol     = sym;
        out->key        = key;
        out->pointer    = ptr;
    } else {
        if (out->tone == 0u) out->tone = d_tone;
        out->mono       = out->mono || d_mono;
        out->badge      = out->badge || d_badge;
        out->centered   = out->centered || d_centered;
        if (!out->symbol || lean_string_byte_size(out->symbol) == 0u) out->symbol = sym;
        out->chevron    = out->chevron || d_chevron;
        if (out->swipe == 0u) out->swipe = d_swipe;
        out->selected   = out->selected || d_selected;
        out->menu       = out->menu || d_menu;
        if (!out->key || lean_string_byte_size(out->key) == 0u) out->key = key;
        if (!out->pointer || lean_string_byte_size(out->pointer) == 0u) out->pointer = ptr;
        out->selectable = out->selectable || d_selectable;
    }
}

static void emit_decor_prop(struct ln_jbuf * j, const struct flat_decor * d, int * need_comma) {
    if (!d || !d->has_decor) return;
    if (*need_comma) j_ch(j, ',');
    *need_comma = 1;
    j_raw(j, "\"decor\":{\"badge\":"); j_bool(j, d->badge);
    j_raw(j, ",\"centered\":"); j_bool(j, d->centered);
    j_raw(j, ",\"chevron\":"); j_bool(j, d->chevron);
    j_raw(j, ",\"key\":");
    if (d->key) j_lstr(j, d->key); else j_raw(j, "\"\"");
    j_raw(j, ",\"menu\":"); j_bool(j, d->menu);
    j_raw(j, ",\"mono\":"); j_bool(j, d->mono);
    j_raw(j, ",\"pointer\":");
    if (d->pointer) j_lstr(j, d->pointer); else j_raw(j, "\"\"");
    j_raw(j, ",\"selectable\":"); j_bool(j, d->selectable);
    j_raw(j, ",\"selected\":"); j_bool(j, d->selected);
    j_raw(j, ",\"swipe\":\""); j_raw(j, swipe_str(d->swipe));
    j_raw(j, "\",\"symbol\":");
    if (d->symbol) j_lstr(j, d->symbol); else j_raw(j, "\"\"");
    j_raw(j, ",\"tone\":\""); j_raw(j, tone_str(d->tone));
    j_raw(j, "\"}");
}

static void emit_wire_node(struct ln_jbuf * j, lean_object * w, const struct flat_decor * ext_decor, lean_object * ext_id);

static void emit_wire_list(struct ln_jbuf * j, lean_object * xs) {
    j_ch(j, '[');
    int first = 1;
    lean_object * cur = xs;
    while (!lean_is_scalar(cur) && !j->overflow) {
        if (!first) j_ch(j, ',');
        first = 0;
        emit_wire_node(j, lean_ctor_get(cur, 0), NULL, NULL);
        cur = lean_ctor_get(cur, 1);
    }
    j_ch(j, ']');
}

static void emit_str_list(struct ln_jbuf * j, lean_object * xs) {
    j_ch(j, '[');
    int first = 1;
    lean_object * cur = xs;
    while (!lean_is_scalar(cur) && !j->overflow) {
        if (!first) j_ch(j, ',');
        first = 0;
        j_lstr(j, lean_ctor_get(cur, 0));
        cur = lean_ctor_get(cur, 1);
    }
    j_ch(j, ']');
}

static void emit_id_prop(struct ln_jbuf * j, lean_object * id, int * need_comma) {
    if (!id) return;
    if (*need_comma) j_ch(j, ',');
    *need_comma = 1;
    j_raw(j, "\"id\":");
    j_lstr(j, id);
}

static void comma_if(struct ln_jbuf * j, int * need_comma) {
    if (*need_comma) j_ch(j, ',');
    *need_comma = 1;
}

/* MailVault v3 Wire constructor tags:
 *   0..24: text..page
 *   25: document (doc : String) (remote : Bool)
 *   26: empty (title icon message : String) (children : List Wire)
 *   27: disclosure (title : String) (expanded : Bool) (children : List Wire)
 *   28: stepper (label : String) (value lo hi : Nat) (detail : String)
 *   29: identified (id : String) (child : Wire)
 *   30: decorated (d : Decor) (child : Wire)
 */
static void emit_wire_node(struct ln_jbuf * j, lean_object * w, const struct flat_decor * ext_decor, lean_object * ext_id) {
    if (j->overflow || !w) return;
    struct flat_decor dec;
    if (ext_decor) dec = *ext_decor;
    else { dec.has_decor = 0u; dec.symbol = NULL; dec.key = NULL; dec.pointer = NULL; }
    lean_object * id = ext_id;

    for (;;) {
        unsigned tag = lean_obj_tag(w);
        if (tag == 29u) { /* identified i w */
            if (!id) id = lean_ctor_get(w, 0);
            w = lean_ctor_get(w, 1);
        } else if (tag == 30u) { /* decorated d w */
            decor_merge_into(&dec, lean_ctor_get(w, 0));
            w = lean_ctor_get(w, 1);
        } else {
            break;
        }
    }

    j_ch(j, '{');
    int c = 0;
    unsigned tag = lean_obj_tag(w);
    const struct flat_decor * dp = dec.has_decor ? &dec : NULL;

    switch (tag) {
        case 0u: { /* text s style */
            emit_decor_prop(j, dp, &c);
            emit_id_prop(j, id, &c);
            comma_if(j, &c); j_raw(j, "\"s\":"); j_lstr(j, lean_ctor_get(w, 0));
            comma_if(j, &c); j_raw(j, "\"style\":\""); j_raw(j, text_style_str(lean_ctor_get_uint8(w, sizeof(void *) * 1)));
            j_raw(j, "\",\"t\":\"text\"");
            break;
        }
        case 1u: { /* col cs */
            comma_if(j, &c); j_raw(j, "\"c\":"); emit_wire_list(j, lean_ctor_get(w, 0));
            emit_decor_prop(j, dp, &c);
            emit_id_prop(j, id, &c);
            comma_if(j, &c); j_raw(j, "\"t\":\"col\"");
            break;
        }
        case 2u: { /* row cs */
            comma_if(j, &c); j_raw(j, "\"c\":"); emit_wire_list(j, lean_ctor_get(w, 0));
            emit_decor_prop(j, dp, &c);
            emit_id_prop(j, id, &c);
            comma_if(j, &c); j_raw(j, "\"t\":\"row\"");
            break;
        }
        case 3u: { /* button l r en */
            uint8_t role = lean_ctor_get_uint8(w, sizeof(void *) * 1);
            uint8_t en   = lean_ctor_get_uint8(w, sizeof(void *) * 1 + 1u);
            emit_decor_prop(j, dp, &c);
            comma_if(j, &c); j_raw(j, "\"enabled\":"); j_bool(j, en);
            emit_id_prop(j, id, &c);
            comma_if(j, &c); j_raw(j, "\"label\":"); j_lstr(j, lean_ctor_get(w, 0));
            comma_if(j, &c); j_raw(j, "\"role\":\""); j_raw(j, button_role_str(role));
            j_raw(j, "\",\"t\":\"button\"");
            break;
        }
        case 4u: { /* field p v s */
            uint8_t sub = lean_ctor_get_uint8(w, sizeof(void *) * 2);
            emit_decor_prop(j, dp, &c);
            emit_id_prop(j, id, &c);
            comma_if(j, &c); j_raw(j, "\"placeholder\":"); j_lstr(j, lean_ctor_get(w, 0));
            comma_if(j, &c); j_raw(j, "\"submits\":"); j_bool(j, sub);
            comma_if(j, &c); j_raw(j, "\"t\":\"field\",\"value\":"); j_lstr(j, lean_ctor_get(w, 1));
            break;
        }
        case 5u: { /* toggle l on */
            uint8_t on = lean_ctor_get_uint8(w, sizeof(void *) * 1);
            emit_decor_prop(j, dp, &c);
            emit_id_prop(j, id, &c);
            comma_if(j, &c); j_raw(j, "\"label\":"); j_lstr(j, lean_ctor_get(w, 0));
            comma_if(j, &c); j_raw(j, "\"on\":"); j_bool(j, on);
            comma_if(j, &c); j_raw(j, "\"t\":\"toggle\"");
            break;
        }
        case 6u: { /* divider */
            emit_decor_prop(j, dp, &c);
            emit_id_prop(j, id, &c);
            comma_if(j, &c); j_raw(j, "\"t\":\"divider\"");
            break;
        }
        case 7u: { /* spacer */
            emit_decor_prop(j, dp, &c);
            emit_id_prop(j, id, &c);
            comma_if(j, &c); j_raw(j, "\"t\":\"spacer\"");
            break;
        }
        case 8u: { /* input k l p v s */
            uint8_t kind = lean_ctor_get_uint8(w, sizeof(void *) * 3);
            uint8_t sub  = lean_ctor_get_uint8(w, sizeof(void *) * 3 + 1u);
            emit_decor_prop(j, dp, &c);
            emit_id_prop(j, id, &c);
            comma_if(j, &c); j_raw(j, "\"kind\":\""); j_raw(j, input_kind_str(kind));
            j_raw(j, "\",\"label\":"); j_lstr(j, lean_ctor_get(w, 0));
            j_raw(j, ",\"placeholder\":"); j_lstr(j, lean_ctor_get(w, 1));
            j_raw(j, ",\"submits\":"); j_bool(j, sub);
            j_raw(j, ",\"t\":\"input\",\"value\":"); j_lstr(j, lean_ctor_get(w, 2));
            break;
        }
        case 9u: { /* list cs */
            comma_if(j, &c); j_raw(j, "\"c\":"); emit_wire_list(j, lean_ctor_get(w, 0));
            emit_decor_prop(j, dp, &c);
            emit_id_prop(j, id, &c);
            comma_if(j, &c); j_raw(j, "\"t\":\"list\"");
            break;
        }
        case 10u: { /* section h f cs */
            comma_if(j, &c); j_raw(j, "\"c\":"); emit_wire_list(j, lean_ctor_get(w, 2));
            emit_decor_prop(j, dp, &c);
            comma_if(j, &c); j_raw(j, "\"footer\":"); j_lstr(j, lean_ctor_get(w, 1));
            j_raw(j, ",\"header\":"); j_lstr(j, lean_ctor_get(w, 0));
            emit_id_prop(j, id, &c);
            comma_if(j, &c); j_raw(j, "\"t\":\"section\"");
            break;
        }
        case 11u: { /* labeled l v */
            emit_decor_prop(j, dp, &c);
            emit_id_prop(j, id, &c);
            comma_if(j, &c); j_raw(j, "\"label\":"); j_lstr(j, lean_ctor_get(w, 0));
            j_raw(j, ",\"t\":\"labeled\",\"value\":"); j_lstr(j, lean_ctor_get(w, 1));
            break;
        }
        case 12u: { /* screen t b cs r lt d */
            uint8_t b  = lean_ctor_get_uint8(w, sizeof(void *) * 3);
            uint8_t rf = lean_ctor_get_uint8(w, sizeof(void *) * 3 + 1u);
            uint8_t lt = lean_ctor_get_uint8(w, sizeof(void *) * 3 + 2u);
            size_t  dpv = lean_unbox(lean_ctor_get(w, 2));
            comma_if(j, &c); j_raw(j, "\"back\":"); j_bool(j, b);
            j_raw(j, ",\"c\":"); emit_wire_list(j, lean_ctor_get(w, 1));
            emit_decor_prop(j, dp, &c);
            comma_if(j, &c); j_raw(j, "\"depth\":"); j_u64(j, dpv);
            emit_id_prop(j, id, &c);
            comma_if(j, &c); j_raw(j, "\"largeTitle\":"); j_bool(j, lt);
            j_raw(j, ",\"refreshable\":"); j_bool(j, rf);
            j_raw(j, ",\"t\":\"screen\",\"title\":"); j_lstr(j, lean_ctor_get(w, 0));
            break;
        }
        case 13u: { /* toolbar cs p */
            comma_if(j, &c); j_raw(j, "\"c\":"); emit_wire_list(j, lean_ctor_get(w, 0));
            emit_decor_prop(j, dp, &c);
            emit_id_prop(j, id, &c);
            comma_if(j, &c); j_raw(j, "\"placement\":\""); j_raw(j, placement_str(lean_ctor_get_uint8(w, sizeof(void *) * 1)));
            j_raw(j, "\",\"t\":\"toolbar\"");
            break;
        }
        case 14u: { /* tabs ls is sel cs */
            comma_if(j, &c); j_raw(j, "\"c\":"); emit_wire_list(j, lean_ctor_get(w, 3));
            emit_decor_prop(j, dp, &c);
            comma_if(j, &c); j_raw(j, "\"icons\":"); emit_str_list(j, lean_ctor_get(w, 1));
            emit_id_prop(j, id, &c);
            comma_if(j, &c); j_raw(j, "\"labels\":"); emit_str_list(j, lean_ctor_get(w, 0));
            j_raw(j, ",\"selected\":"); j_u64(j, lean_unbox(lean_ctor_get(w, 2)));
            j_raw(j, ",\"t\":\"tabs\"");
            break;
        }
        case 15u: { /* split sh cs */
            comma_if(j, &c); j_raw(j, "\"c\":"); emit_wire_list(j, lean_ctor_get(w, 1));
            emit_decor_prop(j, dp, &c);
            emit_id_prop(j, id, &c);
            comma_if(j, &c); j_raw(j, "\"shown\":"); j_u64(j, lean_unbox(lean_ctor_get(w, 0)));
            j_raw(j, ",\"t\":\"split\"");
            break;
        }
        case 16u: { /* sheet t d cs lt sz */
            uint8_t d  = lean_ctor_get_uint8(w, sizeof(void *) * 2);
            uint8_t lt = lean_ctor_get_uint8(w, sizeof(void *) * 2 + 1u);
            uint8_t sz = lean_ctor_get_uint8(w, sizeof(void *) * 2 + 2u);
            comma_if(j, &c); j_raw(j, "\"c\":"); emit_wire_list(j, lean_ctor_get(w, 1));
            emit_decor_prop(j, dp, &c);
            comma_if(j, &c); j_raw(j, "\"dismissable\":"); j_bool(j, d);
            emit_id_prop(j, id, &c);
            comma_if(j, &c); j_raw(j, "\"largeTitle\":"); j_bool(j, lt);
            j_raw(j, ",\"size\":\""); j_raw(j, sheet_size_str(sz));
            j_raw(j, "\",\"t\":\"sheet\",\"title\":"); j_lstr(j, lean_ctor_get(w, 0));
            break;
        }
        case 17u: { /* alert t m cs st */
            comma_if(j, &c); j_raw(j, "\"c\":"); emit_wire_list(j, lean_ctor_get(w, 2));
            emit_decor_prop(j, dp, &c);
            emit_id_prop(j, id, &c);
            comma_if(j, &c); j_raw(j, "\"message\":"); j_lstr(j, lean_ctor_get(w, 1));
            j_raw(j, ",\"style\":\""); j_raw(j, alert_style_str(lean_ctor_get_uint8(w, sizeof(void *) * 3)));
            j_raw(j, "\",\"t\":\"alert\",\"title\":"); j_lstr(j, lean_ctor_get(w, 0));
            break;
        }
        case 18u: { /* picker l os sel */
            emit_decor_prop(j, dp, &c);
            emit_id_prop(j, id, &c);
            comma_if(j, &c); j_raw(j, "\"label\":"); j_lstr(j, lean_ctor_get(w, 0));
            j_raw(j, ",\"options\":"); emit_str_list(j, lean_ctor_get(w, 1));
            j_raw(j, ",\"selected\":"); j_u64(j, lean_unbox(lean_ctor_get(w, 2)));
            j_raw(j, ",\"t\":\"picker\"");
            break;
        }
        case 19u: { /* progress l */
            emit_decor_prop(j, dp, &c);
            emit_id_prop(j, id, &c);
            comma_if(j, &c); j_raw(j, "\"label\":"); j_lstr(j, lean_ctor_get(w, 0));
            j_raw(j, ",\"t\":\"progress\"");
            break;
        }
        case 20u: { /* icon n */
            emit_decor_prop(j, dp, &c);
            emit_id_prop(j, id, &c);
            comma_if(j, &c); j_raw(j, "\"name\":"); j_lstr(j, lean_ctor_get(w, 0));
            j_raw(j, ",\"t\":\"icon\"");
            break;
        }
        case 21u: { /* qr t */
            emit_decor_prop(j, dp, &c);
            emit_id_prop(j, id, &c);
            comma_if(j, &c); j_raw(j, "\"t\":\"qr\",\"text\":"); j_lstr(j, lean_ctor_get(w, 0));
            break;
        }
        case 22u: { /* share l t f */
            uint8_t f = lean_ctor_get_uint8(w, sizeof(void *) * 2);
            emit_decor_prop(j, dp, &c);
            comma_if(j, &c); j_raw(j, "\"file\":"); j_bool(j, f);
            emit_id_prop(j, id, &c);
            comma_if(j, &c); j_raw(j, "\"label\":"); j_lstr(j, lean_ctor_get(w, 0));
            j_raw(j, ",\"t\":\"share\",\"text\":"); j_lstr(j, lean_ctor_get(w, 1));
            break;
        }
        case 23u: { /* link l u */
            emit_decor_prop(j, dp, &c);
            emit_id_prop(j, id, &c);
            comma_if(j, &c); j_raw(j, "\"label\":"); j_lstr(j, lean_ctor_get(w, 0));
            j_raw(j, ",\"t\":\"link\",\"url\":"); j_lstr(j, lean_ctor_get(w, 1));
            break;
        }
        case 24u: { /* page p */
            emit_decor_prop(j, dp, &c);
            emit_id_prop(j, id, &c);
            comma_if(j, &c); j_raw(j, "\"path\":"); j_lstr(j, lean_ctor_get(w, 0));
            j_raw(j, ",\"t\":\"page\"");
            break;
        }
        case 25u: { /* document doc remote -> plain caption fallback on bare-metal FB */
            emit_decor_prop(j, dp, &c);
            emit_id_prop(j, id, &c);
            comma_if(j, &c); j_raw(j, "\"s\":\"HTML message (tap Show as text)\",\"style\":\"caption\",\"t\":\"text\"");
            break;
        }
        case 26u: { /* empty t i m cs */
            comma_if(j, &c); j_raw(j, "\"c\":"); emit_wire_list(j, lean_ctor_get(w, 3));
            emit_decor_prop(j, dp, &c);
            comma_if(j, &c); j_raw(j, "\"icon\":"); j_lstr(j, lean_ctor_get(w, 1));
            emit_id_prop(j, id, &c);
            comma_if(j, &c); j_raw(j, "\"message\":"); j_lstr(j, lean_ctor_get(w, 2));
            j_raw(j, ",\"t\":\"empty\",\"title\":"); j_lstr(j, lean_ctor_get(w, 0));
            break;
        }
        case 27u: { /* disclosure t e cs */
            comma_if(j, &c); j_raw(j, "\"c\":"); emit_wire_list(j, lean_ctor_get(w, 1));
            emit_decor_prop(j, dp, &c);
            comma_if(j, &c); j_raw(j, "\"expanded\":"); j_bool(j, lean_ctor_get_uint8(w, sizeof(void *) * 2));
            emit_id_prop(j, id, &c);
            comma_if(j, &c); j_raw(j, "\"t\":\"disclosure\",\"title\":"); j_lstr(j, lean_ctor_get(w, 0));
            break;
        }
        case 28u: { /* stepper l v lo hi d */
            emit_decor_prop(j, dp, &c);
            comma_if(j, &c); j_raw(j, "\"detail\":"); j_lstr(j, lean_ctor_get(w, 4));
            j_raw(j, ",\"hi\":"); j_u64(j, lean_unbox(lean_ctor_get(w, 3)));
            emit_id_prop(j, id, &c);
            comma_if(j, &c); j_raw(j, "\"label\":"); j_lstr(j, lean_ctor_get(w, 0));
            j_raw(j, ",\"lo\":"); j_u64(j, lean_unbox(lean_ctor_get(w, 2)));
            j_raw(j, ",\"t\":\"stepper\",\"value\":"); j_u64(j, lean_unbox(lean_ctor_get(w, 1)));
            break;
        }
        default: {
            j_raw(j, "\"t\":\"spacer\"");
            break;
        }
    }
    j_ch(j, '}');
}

int mv_wire_to_json(b_lean_obj_arg wire, char * buf, int cap) {
    if (!wire || !buf || cap < 4) return -1;
    struct ln_jbuf j;
    j.buf = buf;
    j.len = 0;
    j.cap = cap;
    j.overflow = 0;
    buf[0] = '\0';
    emit_wire_node(&j, (lean_object *)wire, NULL, NULL);
    return j.overflow ? -1 : j.len;
}

void mv_node_to_event(const ln_fb_node_t * node, lean_object ** out_path, lean_object ** out_ev) {
    lean_object * path = lean_box(0);
    for (int i = node->wire_path_len - 1; i >= 0; i--) {
        int idx = node->wire_path[i];
        lean_object * cons = lean_alloc_ctor(1, 2, 0);
        lean_ctor_set(cons, 0, lean_box((size_t)(idx >= 0 ? idx : 0)));
        lean_ctor_set(cons, 1, path);
        path = cons;
    }
    *out_path = path;

    /* LeanNative.Event tags: 0=click, 1=input s, 2=submit, 3=toggle b, 4=select n, 5=dismiss */
    if (str_eq_c(node->role, "switch") || str_eq_c(node->role, "toggle")) {
        lean_object * ev = lean_alloc_ctor(3, 0, 1);
        lean_ctor_set_uint8(ev, 0u, node->toggle_on ? 0u : 1u);
        *out_ev = ev;
    } else if (str_eq_c(node->role, "tab")) {
        lean_object * ev = lean_alloc_ctor(4, 1, 0);
        lean_ctor_set(ev, 0, lean_box((size_t)(node->tab_index >= 0 ? node->tab_index : 0)));
        *out_ev = ev;
    } else if (str_eq_c(node->role, "picker")) {
        int next = (node->option_count > 0) ? ((node->option_selected + 1) % node->option_count) : 0;
        lean_object * ev = lean_alloc_ctor(4, 1, 0);
        lean_ctor_set(ev, 0, lean_box((size_t)next));
        *out_ev = ev;
    } else if (str_eq_c(node->role, "input") || str_eq_c(node->role, "field") ||
               str_eq_c(node->role, "secureField") || str_eq_c(node->role, "textArea")) {
        lean_object * ev = lean_alloc_ctor(1, 1, 0);
        lean_ctor_set(ev, 0, lean_mk_string(node->value));
        *out_ev = ev;
    } else {
        *out_ev = lean_box(0); /* Event.click */
    }
}
