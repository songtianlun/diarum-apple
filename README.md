# Diarum for Apple devices

A native SwiftUI client for a self-hosted [Diarum](https://github.com/songtianlun/diarum)
server. Made for iPhone (iOS 17 or later), without third-party dependencies.
`DiarumCore`, which holds everything but the interface, also builds for macOS,
so other Apple platforms can follow in this repository.

[中文说明](#中文)

- **Local first.** The whole diary is in a SQLite database on the phone.
  Reading, writing, searching and the calendar never wait for the network.
- **Syncs by itself**: a few seconds after an edit, when the app opens, when
  the network returns, every minute while open, and now and then in the
  background. Edits made in two places at once are merged paragraph by
  paragraph; where both changed the same one, both versions are kept.
- **Media within limits.** Photos and videos are cached up to a size and age
  you choose; what was not viewed for longest goes first. Media that is not
  uploaded yet is never removed.
- **Native editor** (TextKit 2) for the formatting of the web editor. HTML it
  does not know is shown and saved back unchanged.
- **Six colour schemes**, each for light and dark mode.

## Requirements

A Diarum server with the `/api/v1/sync` endpoints (on `main` since
[#137](https://github.com/songtianlun/diarum/pull/137)). With an older one the app says that the server must be updated.

## Building

Open `Diarum.xcodeproj` in Xcode 16 or later, choose your team under *Signing &
Capabilities* (and a bundle identifier of your own), and run.

## Layout

| Path | What |
|---|---|
| `DiarumCore/` | Database, entry format, merging, syncing, media cache. No UI; also builds on Linux |
| `Diarum/` | The app |
| `DiarumUITests/` | Drives the app against a real server and takes screenshots |
| `Scripts/seed.go` | Fills a server with a demo diary |
| `Scripts/strings.py` | Checks that every string has an English translation |

## Testing

```bash
cd DiarumCore && swift test                          # on Linux: apt install libsqlite3-dev
DIARUM_TEST_SERVER=http://127.0.0.1:8090 swift test  # also against a real server
```

CI runs everything, including the UI tests, and keeps
the screenshots as an artifact.

## Releasing

```bash
git tag v1.2.3 && git push origin v1.2.3
```

This builds an IPA with that version and adds it to the
[release](https://github.com/songtianlun/diarum-apple/releases). The IPA is not signed:
install it with a tool such as Sideloadly or AltStore, which signs it with your Apple ID.

## 中文

[Diarum（吾身）](https://github.com/songtianlun/diarum) 的原生 Apple 客户端，SwiftUI 编写，专为 iPhone 设计。

- **本地优先**：全部日记保存在手机的 SQLite 数据库里，读写、搜索、日历都不等网络。
- **自动同步**：编辑后几秒、打开 App、网络恢复、前台每分钟以及后台定期同步；两处同时修改会按段落合并，同一段都改了则两份都保留。
- **媒体可控**：照片和视频缓存可设容量上限和未查看天数，最久没看的先清理；没上传的绝不清理。
- **原生编辑器**：基于 TextKit 2，支持网页版的格式；不认识的 HTML 原样保存。
- **六套配色**：纸墨（默认）、橘子汽水、晴空、薄荷、葡萄、向日葵，都有浅色和深色版本。

用 Xcode 16 或更新版本打开 `Diarum.xcodeproj`，在 *Signing & Capabilities* 里选择自己的 Team 即可运行。

也可以从 [Releases](https://github.com/songtianlun/diarum-apple/releases) 下载 IPA。它没有签名，需要用 Sideloadly、AltStore 等工具以自己的 Apple ID 签名安装。推送 `v1.2.3` 这样的 tag 会自动构建并更新 Release。
