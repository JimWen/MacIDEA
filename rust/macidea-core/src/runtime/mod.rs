//! JSON command dispatch and the exported C ABI.

mod dispatcher;
mod ffi;
pub(crate) mod ffi_v2;

pub(crate) use dispatcher::execute_json;
