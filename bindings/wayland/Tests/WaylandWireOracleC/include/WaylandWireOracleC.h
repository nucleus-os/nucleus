#pragma once
#include <stddef.h>
#include <stdint.h>

int wayland_wire_echo(const char *signature, const uint8_t *request, size_t length,
                      size_t rights, uint8_t *reply, size_t capacity);
