// TokenSteve Windows tray app: taskbar (system tray) icon showing GPT
// quota from the local Codex login. Token is read on this machine only
// and sent only to chatgpt.com via the system curl.exe.
#![windows_subsystem = "windows"]

use std::process::Command;
use std::time::Duration;
use tao::event_loop::{ControlFlow, EventLoopBuilder};
use tray_icon::menu::{Menu, MenuEvent, MenuItem};
use tray_icon::{Icon, TrayIconBuilder};

fn quota_text() -> String {
    let home = std::env::var("USERPROFILE").unwrap_or_default();
    let path = format!("{home}\\.codex\\auth.json");
    let Ok(text) = std::fs::read_to_string(path) else {
        return "TokenSteve：找不到 Codex 登入".into();
    };
    let Ok(auth) = serde_json::from_str::<serde_json::Value>(&text) else {
        return "TokenSteve：auth 解析失敗".into();
    };
    let tokens = auth.get("tokens").cloned().unwrap_or_default();
    let access = tokens
        .get("access_token")
        .and_then(|v| v.as_str())
        .unwrap_or("");
    let account = tokens
        .get("account_id")
        .and_then(|v| v.as_str())
        .unwrap_or("");
    if access.is_empty() {
        return "TokenSteve：Codex 未登入".into();
    }
    let output = Command::new("curl.exe")
        .args([
            "-s",
            "--max-time",
            "8",
            "-H",
            &format!("Authorization: Bearer {access}"),
            "-H",
            &format!("ChatGPT-Account-Id: {account}"),
            "-H",
            "User-Agent: codex_cli_rs",
            "https://chatgpt.com/backend-api/wham/usage",
        ])
        .output();
    let Ok(output) = output else {
        return "TokenSteve：curl 失敗".into();
    };
    let Ok(usage) = serde_json::from_slice::<serde_json::Value>(&output.stdout) else {
        return "TokenSteve：額度查詢失敗".into();
    };
    let limit = usage.get("rate_limit").cloned().unwrap_or_default();
    let pct = |key: &str| {
        limit
            .get(key)
            .and_then(|w| w.get("used_percent"))
            .and_then(|v| v.as_f64())
            .map(|v| format!("{v:.0}%"))
            .unwrap_or_else(|| "-".into())
    };
    format!(
        "GPT 額度 5 小時 {} · 每週 {}",
        pct("primary_window"),
        pct("secondary_window")
    )
}

fn main() {
    let event_loop = EventLoopBuilder::new().build();
    let menu = Menu::new();
    let status = MenuItem::new("TokenSteve", false, None);
    let refresh = MenuItem::new("重新整理", true, None);
    let quit = MenuItem::new("結束", true, None);
    let _ = menu.append(&status);
    let _ = menu.append(&refresh);
    let _ = menu.append(&quit);

    let png = include_bytes!("../steve.png");
    let img = image::load_from_memory(png)
        .expect("steve icon")
        .into_rgba8();
    let (w, h) = img.dimensions();
    let icon = Icon::from_rgba(img.into_raw(), w, h).expect("tray icon");

    let tray = TrayIconBuilder::new()
        .with_menu(Box::new(menu))
        .with_tooltip("TokenSteve")
        .with_icon(icon)
        .build()
        .expect("tray icon");

    let mut last = std::time::Instant::now() - Duration::from_secs(600);
    event_loop.run(move |_event, _, control_flow| {
        *control_flow = ControlFlow::WaitUntil(
            std::time::Instant::now() + Duration::from_secs(5),
        );
        if last.elapsed() >= Duration::from_secs(300) {
            last = std::time::Instant::now();
            let text = quota_text();
            status.set_text(&text);
            let _ = tray.set_tooltip(Some(&text));
        }
        if let Ok(event) = MenuEvent::receiver().try_recv() {
            if event.id == quit.id() {
                *control_flow = ControlFlow::Exit;
            } else if event.id == refresh.id() {
                last = std::time::Instant::now() - Duration::from_secs(600);
            }
        }
    });
}
