#pragma once
#ifdef __cplusplus
extern "C" {
#endif
typedef struct {
    float width, height, delta, x, y, fps, cpu, queue, memory;
    int action;
} ShowInput;
void label(const char *text, float x, float y, float size, unsigned color, int weight, int align);
void landscape(float x, float y, float w, float h, int palette, float time, float relief,
               int preview);
void glass(float x, float y, float r, float blur);
void icon(int kind, float x, float y, float size, unsigned color);
#ifdef __cplusplus
}
#endif
