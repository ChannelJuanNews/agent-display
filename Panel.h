#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// Call from one serial queue. On a failed transfer the next frame will reconnect.
bool panelPresent(const uint8_t *bytes, size_t length);
const char *panelError(void);
void panelClose(void);
