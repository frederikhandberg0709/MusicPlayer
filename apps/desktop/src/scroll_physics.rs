//! QML singleton that attaches native rubber-band overscroll to scroll views.
//!
//! Usage from QML (on a ListView / GridView / Flickable with
//! `boundsBehavior: Flickable.StopAtBounds`):
//!
//! ```qml
//! Component.onCompleted: ScrollPhysics.installOverscrollFilter(myList)
//! ```

#[cxx_qt::bridge]
mod ffi {
    unsafe extern "C++" {
        include!("cxx-qt-lib/qvariant.h");
        type QVariant = cxx_qt_lib::QVariant;

        include!("scroll_physics.h");
        #[cxx_name = "installOverscrollFilter"]
        fn install_overscroll_filter(item: &QVariant);
    }

    extern "RustQt" {
        #[qobject]
        #[qml_element]
        #[qml_singleton]
        type ScrollPhysics = super::ScrollPhysicsRust;

        #[qinvokable]
        #[cxx_name = "installOverscrollFilter"]
        fn install_overscroll_filter(self: &ScrollPhysics, item: &QVariant);
    }
}

#[derive(Default)]
pub struct ScrollPhysicsRust;

impl ffi::ScrollPhysics {
    fn install_overscroll_filter(&self, item: &ffi::QVariant) {
        ffi::install_overscroll_filter(item);
    }
}
