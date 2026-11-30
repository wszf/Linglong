# 玲珑（Linglong）

仓库目录仍为 `MacArchiver`。应用的用户可见名称为「玲珑」，可执行文件与 Bundle ID 末段为 `Linglong`（`com.wszf.Linglong`）。

原生 SwiftUI + AppKit macOS 压缩包管理器（Apple Silicon `arm64`，macOS 14+），对标 WinRAR 式压缩包浏览、解压、创建、加密、完整性测试与 Finder 集成体验。

## 后端引擎与许可声明

- 本应用捆绑 **7-Zip 官方 macOS 发行包** 中的 `7zz`（由 `Scripts/fetch-7zz.sh` 从官方发布通道拉取并校验 SHA256、`arm64` 架构以及 `Codecs:` 段中的 `Rar1`/`Rar2`/`Rar3`/`Rar5` 解码器）。
- **禁止使用 Homebrew 的 `7zz`**：Homebrew `sevenzip` 以 `DISABLE_RAR_COMPRESS=1` 编译，缺少 RAR 解码器，无法解压压缩的 RAR / RAR5 文件。
- 许可证：官方 `7zz` 遵循 **GNU LGPL-2.1-or-later + BSD-3-Clause + unRAR restriction**。应用以独立子进程方式调用 `Contents/Helpers/7zz`（用户可按 LGPL 条款替换），并在应用内「关于玲珑」窗口展示完整许可声明与官方 `License.txt`。遵守 unRAR 限制，本应用不提供创建 RAR 功能。

## 安全与沙盒说明

- v1 **关闭 App Sandbox**（开启 Hardened Runtime），以支持任意目录打开压缩包、解压到任意目标以及向 Finder 拖放承诺位置写入文件。详见 `App/MacArchiver.entitlements`。

## 构建、运行与测试

```bash
# 1. 拉取并校验官方 7zz（Scripts/build.sh 与 Scripts/test.sh 也会自动执行）
Scripts/fetch-7zz.sh

# 2. 构建 Linglong.app
Scripts/build.sh

# 3. 运行全部核心单测/集成测试并构建应用
Scripts/test.sh

# 4. 打开构建产物
open build/DerivedData/Build/Products/Debug/Linglong.app
```

## Finder 集成与设为默认打开方式

应用在 `App/Info.plist` 中以 `CFBundleTypeRole = Viewer`、`LSHandlerRank = Alternate` 注册了 ZIP、RAR、7z、TAR、GZ、BZ2、XZ 及 `.tar.gz` / `.tgz` / `.tar.bz2` / `.tbz` / `.tbz2` / `.tar.xz` / `.txz`（并导入 macOS 14 兼容的 `UTImportedTypeDeclarations`）。

若构建后 Finder 尚未刷新，可执行：

```bash
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f \
  build/DerivedData/Build/Products/Debug/Linglong.app
```

如需将某类压缩包设为默认由玲珑双击打开（覆盖系统「归档实用工具」），请在 Finder 中选中该类型文件 → **显示简介（⌘I）** → **打开方式** → 选择 **玲珑** → 点击 **全部更改…**。

手动验收清单见 [docs/QA.md](docs/QA.md)。

## 已知限制（v1）

- 仅支持 Apple Silicon（`arm64`）、macOS 14.0 及以上系统。
- 默认使用 UTF-8（`-sccUTF-8`）；老旧 Windows ZIP 中的 GBK / CP437 非 UTF-8 文件名在 v1 中可能出现乱码。
- 不支持创建 RAR / RAR5、包内就地增删改、分卷创建、压缩包修复与自解压可执行文件。
