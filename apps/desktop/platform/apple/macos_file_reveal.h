#pragma once

#ifdef __cplusplus
extern "C" {
#endif

/// Opens a Finder window with the file at `utf8_path` selected.
/// Returns false when the path is empty or the file no longer exists.
bool macos_reveal_in_finder(const char *utf8_path);

#ifdef __cplusplus
}
#endif
