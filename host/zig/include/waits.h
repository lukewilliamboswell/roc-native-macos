#ifndef ROC_NATIVE_MACOS_WAITS_H
#define ROC_NATIVE_MACOS_WAITS_H

#include "../../roc_swift_abi.h"

// The hosted functions that wait, by the names that Roc calls. The compiled code of
// every app names some of them, so every app links this object, which needs nothing of
// the worker runtime. They call the runtime through a table, as the functions of
// RocGlueHosted.swift call the host through the hooks of the workers.
typedef struct waits_table waits_table;

// Call once, when the app is granted workers, before Roc runs. Until then each of the
// functions ends the app and says that the grant is missing.
void waits_install(const waits_table *table);

#endif
