#ifndef BLOODSNAP_ABI_H
#define BLOODSNAP_ABI_H

#include <stdint.h>

typedef struct {
    double x;
    double y;
    double w;
    double h;
} bs_rect_t;

int32_t bs_init(void);
uint32_t bs_is_trusted(uint32_t prompt);
uint32_t bs_snapshot_displays(void);
int32_t bs_get_snapshot_display(uint32_t index, bs_rect_t *out);
int32_t bs_target_front_window(bs_rect_t *out);
int32_t bs_set_target_frame(double x, double y, double w, double h);
int32_t bs_settled_target_frame(double x, double y, double w, double h, bs_rect_t *out);
int32_t bs_move_target(double x, double y);
int32_t bs_watch_target_resize(double w, double h, bs_rect_t *out);
void bs_release_target(void);
int32_t bs_close_and_mission_control(void);
int32_t bs_register_hotkey(uint32_t id, uint32_t keycode, uint32_t mods);
void bs_unregister_all_hotkeys(void);
uint32_t bs_wait_next_hotkey(void);

#endif
