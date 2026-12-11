// 第一个 Rust 函数：确认工具链没问题。
#[flutter_rust_bridge::frb(sync)]
pub fn greet(name: String) -> String {
    format!("Hello, {name}!")
}

/// `#[frb(init)]`：App 启动、`RustLib.init()` 时自动调用一次。
#[flutter_rust_bridge::frb(init)]
pub fn init_app() {
    flutter_rust_bridge::setup_default_user_utils();
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn greet_works() {
        assert_eq!(greet("world".to_string()), "Hello, world!");
    }
}
