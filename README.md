<p align="center">
  <img src="App/Assets.xcassets/AppIcon.appiconset/icon_256x256.png" width="128" alt="玲珑 Linglong icon">
</p>

<h1 align="center">玲珑 Linglong</h1>

<p align="center">
  原生 SwiftUI macOS 压缩包管理器：浏览、解压、创建、测试，一个窗口搞定。<br>
  A native macOS archive manager in the spirit of WinRAR, built with SwiftUI + AppKit.
</p>

<p align="center">
  <a href="../../actions/workflows/ci.yml"><img src="../../actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="../../releases/latest"><img src="https://img.shields.io/badge/download-latest-a46b34" alt="Download"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-lightgrey" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Apple%20Silicon-arm64-lightgrey" alt="arm64">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT"></a>
</p>

| 浏览 | 深色模式 |
|---|---|
| ![浏览压缩包](docs/screenshots/browser-light.png) | ![深色模式](docs/screenshots/browser-dark.png) |
| **解压完成** | **设置** |
| ![解压完成](docs/screenshots/extract-done-light.png) | ![设置](docs/screenshots/settings-light.png) |

## 功能

- **先浏览再解压**：用目录树和文件列表查看压缩包，支持按名称搜索（⌘F）和空格键 Quick Look 预览。
- **格式多**：ZIP、RAR / RAR5、7z、TAR、GZ、BZ2、XZ、ZST、LZMA、Z、CAB、CBZ、CPGZ，以及 `.tar.gz` / `.tgz` / `.tar.bz2` / `.tar.xz` / `.tar.zst` / `.tar.Z` 等压缩 TAR（直接显示里面的文件）。
- **解压**：可全部解压或只解压选中项，显示进度并可取消。「智能解压」会去掉多余的一层目录、处理同名冲突，解压完在 Finder 中定位产出项。可选在成功后把原包移到废纸篓。
- **安全**：解压前检查路径穿越、绝对路径和符号链接 / 硬链接逃逸。下载文件的隔离属性（quarantine）会传给解压出的文件，并保留时间戳。
- **分卷**：自动识别 `.7z.001`、`.z01 + .zip`、`.part1.rar` 等分卷，缺卷时提示。
- **文件名编码**：自动检测旧 Windows ZIP 的 GBK / GB18030、Shift-JIS、Big5 文件名，也可以手动切换。
- **密码**：支持加密 ZIP（AES）和加密头 7z。可选把密码记在钥匙串里。
- **创建压缩包**：ZIP / 7z，可选压缩级别，可用 AES-256 加密（7z 可同时加密文件名）。
- **完整性测试**：包括压缩 TAR 内层的校验。
- **Finder 集成**：支持「打开方式」，把文件拖入窗口即可打开，也能拖出解压。右键「服务」可批量解压。可打开压缩包里嵌套的压缩包。
- **引擎**：官方 7-Zip `7zz`，作为独立子进程运行，带完整 RAR5 解码器。

## 安装

1. 在 [Releases](../../releases/latest) 下载 `Linglong-<版本>-macOS-arm64.dmg`（或 `.zip`），把「玲珑」拖进「应用程序」。
2. 发布包只做了 ad-hoc 签名，**没有经过 Apple 公证**。第一次打开时 macOS 可能提示“已损坏”或“无法验证开发者”。在终端执行一次：

   ```bash
   xattr -dr com.apple.quarantine /Applications/Linglong.app
   ```

   也可以在 Finder 里右键 → 打开，或者到「系统设置 → 隐私与安全性」里点「仍要打开」。
3. 可以用 `SHA256SUMS.txt` 核对下载文件（`shasum -a 256 -c SHA256SUMS.txt`）。

## 设为默认解压程序

在「设置 → 默认程序」中可查看每种压缩格式当前的默认打开方式，并按格式单独或批量切换为玲珑：

- **一键设置常用格式**：点击「全部设为玲珑」仅批量修改 ZIP、RAR、7z、TAR、GZIP、BZIP2、XZ、Zstandard 等常用压缩格式，执行过程中可随时点击「停止」，结束后会在顶部摘要卡显示本次已设置与未完成的格式。
- **系统类型单独管理与二次确认**：`.dmg`、`.iso`、`.wim`、`.chm`、`.deb`、`.rpm`、`.jar`、`.apk`、`.ipa` 等归入带警示样式的「系统类型（建议保持系统默认）」卡片，批量操作不会改动；单独设为玲珑前会弹出确认对话框说明影响（如磁盘映像双击将直接解压而非挂载）。若系统中只有玲珑声明了某类型，状态会标示为「唯一支持」。
- **一键恢复原默认程序**：首次由玲珑接管某类型时会自动记住原来的默认程序（`.dmg` / `.iso` 同时内置 `DiskImageMounter` 系统回退），之后可直接在对应行点击「恢复为 …」一键切回原程序（无需二次确认）。如需改用其他应用，也可在 Finder 中选中该类型文件 → 显示简介（⌘I）→ 打开方式 → 全部更改…
- **双后缀与安装位置说明**：`.tar.gz`、`.tar.bz2`、`.tar.xz` 在 macOS 中按最后后缀归属外层压缩类型，设置「GZIP」「BZIP2」「XZ」即可分别覆盖；请先将「玲珑」移至「应用程序」文件夹后再设置默认程序。

## 打开即解压

在 Finder 中双击或通过「打开方式」用玲珑打开压缩包时，始终直接解压到压缩包所在目录（不受浏览窗口默认目标设置影响），并在开始解压时即在压缩包旁建立可见文件夹、边解边出现内容；若原目录不可写，会明确弹窗提示改到「下载」或另选位置。紧凑面板会显示实时进度，若由外部打开事件冷启动且无其他窗口，解压完成后自动退出。

- **设置**：在「设置 → 解压策略 → 打开压缩包」中，可将默认行为改为「打开浏览窗口」，或关闭「解压完成后若无其他窗口则自动退出」。
- **`⌥` 临时切换**：打开压缩包时按住 `⌥` 键会临时切换为另一种方式。
- **菜单与拖入仍为浏览**：从玲珑菜单「打开压缩包…」（⌘O）或将文件拖入窗口，始终进入浏览窗口。
- **智能目标与重名规则**：归档只有单个顶层文件或文件夹时直接解出，包含多项顶层内容时自动建立以压缩包命名的文件夹；遇到同名文件或文件夹时绝不覆盖或合并，统一按 `name 2`、`name 3`（带扩展名为 `file 2.txt`）自动重命名。

## 自动更新

玲珑会从本仓库的 GitHub Releases 检查新版本：菜单「玲珑 → 检查更新…」可手动检查，设置里的「软件更新 → 自动检查更新」默认开启（每天一次），也可以跳过某个版本。

选择「下载并安装」后，玲珑会下载对应的 `.zip`，按同一发布里的 `SHA256SUMS.txt` 校验 SHA-256，并检查新应用的 Bundle ID、版本号、最低系统版本和代码签名完整性，通过后退出、原地替换并重新打开。替换时会清除新版本的隔离属性，所以更新后不需要再执行 `xattr`。

- 应用需要放在可写的位置（如「应用程序」文件夹）；直接从 dmg 里运行时无法自动更新。
- 发布包是 ad-hoc 签名，每个版本的签名标识都不同。更新后第一次读取钥匙串里保存的压缩包密码时，系统可能会再次请求授权。
- SHA-256 校验保证下载完整，来源可信度依赖 GitHub 的 HTTPS。

## 从源码构建

需要 Apple Silicon Mac、macOS 14+、Xcode 26+（含 macOS 26 SDK），以及 [XcodeGen](https://github.com/yonaskolb/XcodeGen)。

```bash
brew install xcodegen

# 从官方发布地址下载 7zz 并校验 SHA-256、arm64 架构和 RAR 解码器（build/test 脚本也会自动执行）
Scripts/fetch-7zz.sh

# 构建 Debug 版 Linglong.app
Scripts/build.sh
open build/DerivedData/Build/Products/Debug/Linglong.app

# 构建并运行全部单元测试和集成测试
Scripts/test.sh

# 构建 Release 版并打包成 zip / dmg（输出到 dist/）
CONFIGURATION=Release Scripts/build.sh
Scripts/package-release.sh 0.1.0
```

> 请不要用 Homebrew 的 `7zz`：它编译时去掉了 RAR 解码器，解不开压缩过的 RAR / RAR5。

工程结构：

| 路径 | 内容 |
|---|---|
| `App/`、`Features/` | SwiftUI / AppKit 界面 |
| `Packages/MacArchiverCore` | 核心库（`Domain`、`EngineHost`、`ArchiveKit`）及其测试 |
| `Tests/Fixtures` | 测试用压缩包样本 |
| `Scripts/` | 拉取 7zz、构建、测试、打包脚本 |
| `.github/workflows` | CI（push / PR 时构建并测试）与 Release（推送 `v*` tag 时自动打包发布） |

手动验收清单见 [docs/QA.md](docs/QA.md)。

## 发布流程

```bash
git tag v0.1.0
git push origin v0.1.0
```

推送 tag 后，GitHub Actions 会跑测试、构建 Release 版（arm64、ad-hoc 签名），打包 `.zip`、`.dmg` 和 `SHA256SUMS.txt`，然后创建 GitHub Release。整个流程只用到 `GITHUB_TOKEN`，不需要其他 secrets。

## 已知限制

- 只支持 Apple Silicon（arm64），需要 macOS 14 或更高版本。
- 没有 Developer ID 签名和公证，首次打开需要按上面的步骤处理。
- 关闭了 App Sandbox（开启了 Hardened Runtime），这样才能打开任意目录的文件、解压到任意位置、拖出到 Finder。
- 不能创建 RAR（受 unRAR 许可限制），不能在压缩包内直接增删改文件，不能创建分卷，也不支持修复压缩包和自解压包。

## 许可

- 玲珑的源代码使用 [MIT](LICENSE) 许可。
- 发布包里附带官方 7-Zip `7zz`（LGPL-2.1+、BSD，RAR 部分有 unRAR 限制）。它不在本仓库里，构建时才从官方发布地址下载并校验。详见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

---

## English

**Linglong (玲珑)** is a native archive manager for Apple Silicon Macs running macOS 14+. It is written in SwiftUI + AppKit and uses the official 7-Zip `7zz` engine.

- Opens an archive in a tree and list view, with search and Quick Look. Extracts everything or just the selection, with progress, cancel and smart extraction. Creates ZIP and 7z archives, with AES-256 if you want it, and tests archive integrity.
- Reads ZIP, RAR/RAR5, 7z, TAR (plain or compressed: gz/bz2/xz/zst/Z), CAB, CBZ, CPGZ and more. Detects split volumes, and detects or lets you pick legacy ZIP filename encodings (GBK, Shift-JIS, Big5).
- Checks paths before extracting to block path traversal and link escapes, passes on the quarantine flag, and keeps timestamps.
- Can remember passwords in the Keychain if you allow it, and adds Finder “Open With” and Services entries.

**Install:** download the `.dmg` from [Releases](../../releases/latest). The build is ad-hoc signed and **not notarized**, so on first launch you may need to run
`xattr -dr com.apple.quarantine /Applications/Linglong.app`.

**Build:** `brew install xcodegen && Scripts/test.sh`. This needs Xcode 26+. To make a release, push a `v*` tag and GitHub Actions builds the app and publishes the `.zip`, `.dmg` and SHA-256 checksums.

**License:** MIT for this repository's code. The bundled 7-Zip `7zz` keeps its own license (LGPL-2.1+ / BSD / unRAR restriction). It is downloaded from the official release at build time. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
