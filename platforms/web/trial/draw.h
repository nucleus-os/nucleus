#ifdef __cplusplus
extern "C" {
#endif
int draw(unsigned batch);
void clientQuad(void *, float x, float y, float w, float h);
void *beginBacking(void *, float x, float y, float w, float h);
void imageCommand(void *, float w, float h, int coverage);
void multiplyCommand(void *, float w, float h, float red);
void glyphCommand(void *, unsigned scalar, float x, float y);
void endBacking(void *);
#ifdef __cplusplus
}
#endif
