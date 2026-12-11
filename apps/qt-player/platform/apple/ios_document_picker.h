#ifndef IOS_DOCUMENT_PICKER_H
#define IOS_DOCUMENT_PICKER_H

#ifdef __cplusplus
extern "C" {
#endif

typedef void (*IosDocumentPickedCallback)(const char* path, int is_folder, void* user_data);

/// Restores previously saved security-scoped bookmarks so added iOS folders
/// remain readable across app restarts.
void ios_restore_security_scoped_bookmarks(void);

/// Presents a native iOS UIDocumentPickerViewController to pick a folder
/// (with security-scoped access started and persisted via bookmark).
void ios_present_folder_picker(IosDocumentPickedCallback callback, void* user_data);

/// Presents a native iOS UIDocumentPickerViewController to pick a single audio file
/// (with security-scoped access started).
void ios_present_audio_file_picker(IosDocumentPickedCallback callback, void* user_data);

/// Triggers a medium tactile impact feedback (UIImpactFeedbackGenerator) on iOS,
/// e.g. when a long-press opens a context menu.
void ios_trigger_haptic_impact(void);

#ifdef __cplusplus
}
#endif

#endif // IOS_DOCUMENT_PICKER_H
