# MacArchiver 手动验收清单（QA）

按 `PLAN.md` §6.3 与 §8 整理，适用于构建完成后在 macOS 上逐项人工核验。

## 0. 准备与刷新 LaunchServices

```bash
# 构建并运行全部自动测试
Scripts/test.sh

# 刷新 LaunchServices 注册（使 Finder 识别 MacArchiver 的文档类型）
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f \
  build/DerivedData/Build/Products/Debug/MacArchiver.app
```

> 若双击 `.zip` / `.tar.gz` 等格式时系统仍默认使用「归档实用工具」，请在 Finder 中右键该类型文件 → **显示简介** → **打开方式** → 选择 **MacArchiver** → 点击 **全部更改…**。

---

## 1. Finder 双击与打开方式（C8）

在应用**未启动（冷启动）**与**已运行（热启动）**两种状态下，分别验证双击或右键「打开方式 → MacArchiver」：

- [ ] `.zip`（例如 `Tests/Fixtures/sample.zip`）
- [ ] `.rar` — RAR4（`Tests/Fixtures/sample_rar4.rar`）
- [ ] `.rar` — 真实压缩 RAR5（`Tests/Fixtures/sample_rar5_compressed.rar`）
- [ ] `.7z`（`Tests/Fixtures/sample.7z`）
- [ ] `.tar`（`Tests/Fixtures/sample.tar`）
- [ ] `.gz`（`Tests/Fixtures/sample.txt.gz`）
- [ ] `.bz2`（`Tests/Fixtures/sample.txt.bz2`）
- [ ] `.xz`（`Tests/Fixtures/sample.txt.xz`）
- [ ] `.tar.gz`（`Tests/Fixtures/sample.tar.gz`）— 应直接显示内层文件（`hello.txt`、`docs/`），而非单个 `.tar`
- [ ] `.tgz`（`Tests/Fixtures/renamed_archive.tgz`）— 应直接显示内层文件
- [ ] `.tar.bz2`（`Tests/Fixtures/sample.tar.bz2`）— 应直接显示内层文件
- [ ] `.tbz2`（将 `sample.tar.bz2` 拷贝改名为 `.tbz2` 测试）— 应直接显示内层文件
- [ ] `.tar.xz`（`Tests/Fixtures/sample.tar.xz`）— 应直接显示内层文件
- [ ] `.txz`（将 `sample.tar.xz` 拷贝改名为 `.txz` 测试）— 应直接显示内层文件
- [ ] 重复双击已打开的同一压缩包：应将已有窗口前置，**不重复新建窗口**
- [ ] 冷启动双击压缩包：只打开**一个**窗口（不出现额外空窗口）

---

## 2. 浏览与多列信息（C2）

- [ ] 左侧目录树可展开/折叠并切换右侧列表；路径面包屑与返回上级按钮正常
- [ ] 右侧列表显示：名称（含加密锁标）、原始大小、压缩后大小、修改时间，支持列排序与多选
- [ ] 固实 7z（`sample.7z`）后续条目的「压缩后大小」显示为 `—`，而非 `0 B`
- [ ] 键盘导航：Enter 进入目录、Backspace / `⌘↑` 返回上级

---

## 3. 解压全部 / 选中、进度与取消（C3）

- [ ] 解压全部到指定目录，文件内容一致，勾选「完成后在 Finder 中显示」正常打开
- [ ] 解压选中项（如 `docs/sub/notes.txt`）：在目标目录保留包内相对路径（`目标/docs/sub/notes.txt`）
- [ ] 解压 `.tar.gz` / `.tar.bz2` / `.tar.xz`：解出内层文件而非 `.tar`；进度条显示不确定态而不卡在 0%
- [ ] 覆盖策略四种模式（询问 / 跳过已有文件 / 全部替换 / 自动改名）行为一致
- [ ] 解压大包中途点取消：立即中止 `7zz`，用户目标目录不留残缺文件
- [ ] 尝试解压恶意夹具（`Tests/Fixtures/malicious_*.zip` / `.tar`）：明确报错拦截，目标目录保持干净

---

## 4. 拖放（C4）

- [ ] 拖入打开：把单个或多个压缩包拖入空窗口或已有窗口均可打开（同 URL 不重复开窗）
- [ ] 拖出解压：从子目录（如 `docs/sub/notes.txt`）拖到桌面，文件直接落在桌面（`~/Desktop/notes.txt`），不出现多余的 `~/Desktop/docs/sub/` 层级
- [ ] 拖出目录（如 `docs`）到桌面：整棵子树正确落在 `~/Desktop/docs`

---

## 5. 创建压缩包（C5）

- [ ] 新建 `.zip` 与 `.7z`（不同压缩级别），勾选「创建完成后打开新压缩包」可正常浏览
- [ ] 带密码 7z（勾选加密文件名 `-mhe=on`）与带密码 ZIP（AES-256）创建成功
- [ ] 覆盖已存在的 `.zip` / `.7z`：打开新包后仅含新文件，旧条目不残留
- [ ] 添加不同目录下同名文件（如 `dirA/a.txt` 与 `dirB/a.txt`）：明确提示跨目录重名错误

---

## 6. 带密码压缩包（C6）

- [ ] 打开 `encrypted_headers.7z`：自动弹出密码框；错密码给出「密码错误」重试提示；正确密码（`secret123`）可浏览且后续解压复用内存缓存密码
- [ ] 解压 `encrypted_zip_aes.zip`：弹出密码框；点取消正常中止；错密码可重试；正确密码解压成功
- [ ] 关闭窗口后重新打开同一加密包：需重新输入密码（确认未写入磁盘或钥匙串）

---

## 7. 完整性测试（C7）

- [ ] 测试 `sample.zip`、`sample.7z`、`sample_rar5_compressed.rar`、`sample.tar.gz`：显示「完整性测试通过」
- [ ] 测试 `corrupted_truncated.7z`、`corrupted_truncated.zip`：显示失败并给出错误信息
- [ ] 测试 `corrupted_inner_tar.tar.gz`：显示已校验内层 TAR 且检出 `large.bin` 错误

---

## 8. 进程与许可证合规检查

- [ ] 全部窗口关闭或退出应用后，运行 `pgrep -fl MacArchiver.*7zz` 无残留 `7zz` 子进程
- [ ] 菜单「MacArchiver → 关于 MacArchiver」展示官方 7-Zip 的 LGPL-2.1-or-later + BSD-3-Clause + unRAR 许可声明及 `7zip-License.txt` 原文

---

## 9. 扩展只读格式（D1）

刷新 LaunchServices 后检查：

- [ ] Finder「打开方式」中可看到 MacArchiver（`Alternate`，未抢占系统默认）：`.cab`、`.iso`、`.dmg`、`.wim`、`.chm`、`.lzh`、`.arj`、`.cpio`、`.cpgz`、`.xar`、`.zst`、`.tar.zst`、`.Z`、`.tar.Z`、`.lzma`、`.deb`、`.rpm`、`.zipx`、`.jar`、`.apk`、`.cbz`、`.cbr`、`.001`、`.z01`、`.r00`
- [ ] 确认 `.iso` / `.dmg` 双击默认仍由系统 DiskImageMounter 挂载；通过右键「打开方式 → MacArchiver」可只读浏览其内层文件列表
- [ ] 确认 `.docx` / `.xlsx` / `.pdf` / `.epub` / `.pkg` / `.exe` / `.a` 未出现在 Finder「打开方式」自动注册列表；但通过应用内「文件 → 打开…」或拖入窗口可 best-effort 打开 `.epub` / `.pkg` / `.exe` / `.a`
- [ ] 打开 `.cpgz`（`Tests/Fixtures/sample.cpgz`）正常列出外层 `.cpio` 条目而不报错

---

## 10. 分卷压缩包（D2）

- [ ] 打开 `.7z.001` / `.7z.002`：从任意卷打开均自动归一到 `.001` 并正常浏览与解压；先后打开 `.001` 与 `.002` 仅复用同一窗口
- [ ] 打开 ZIP 分卷（`.z01` + `.zip`）：齐套时从 `.z01` 或 `.zip` 均可打开并完整解压；仅保留 `.z01` 移走 `.zip` 时立即报「缺少主卷」，不触发静默截断
- [ ] 打开 RAR 新旧分卷（`.part1.rar` / `.rar` + `.r00`）：从任意卷打开归一到入口卷；缺卷时报错且目标目录不写入残缺文件

---

## 11. 文件名编码与设置窗口（D3）

- [ ] 打开中文 Windows GBK 编码 ZIP：自动识别为 GB18030，目录树与列表直接显示正常中文；全部解压与仅选中单个中文文件解压结果均正确
- [ ] 打开含 `0x5C` 尾字节的 Shift-JIS ZIP（如 `表.txt`）或 GBK ZIP：列表显示正确文件名，解压与拖出到桌面均不出现多余反斜杠或空目录残留
- [ ] 切换工具栏「编码」菜单（如 GB18030 / Big5 / Shift-JIS / EUC-KR）：列表即时刷新且解压使用所选编码
- [ ] 打开 `.7z` / `.rar` / UTF-8 ZIP：7z/RAR 编码菜单置灰不可用，UTF-8 ZIP 切换编码不破坏带 UTF-8 标记的条目
- [ ] 打开「MacArchiver → 设置…（`⌘,`）」：可修改「默认回退编码」（默认 GB18030），重启后配置持久化且不影响 Finder「打开方式」路由

---

## 12. 解压目标与智能解压（D4）

- [ ] 打开位于可写目录的压缩包并点击「解压全部」：目标目录默认预填为「压缩包所在目录」，且可在 Settings 中切换为「上次使用的目录」或「每次询问」
- [ ] 对只读目录（如只读 DMG 挂载卷）中的压缩包点解压：自动回落至上次目录或「下载」并给出回落提示
- [ ] 默认「仅当顶层不止一项时（智能）」：
  - 单顶层目录或 `MyFolder/` + `__MACOSX/`：直接落为 `目标/MyFolder/`，不再套壳
  - 单文件（如 `.txt.gz`）：直接落为 `目标/sample.txt`
  - 多顶层散文件（如 `sample.zip`）：自动建 `目标/sample/`，若已存在同名目录且选自动改名则建 `目标/sample (1)/`
- [ ] 「总是创建根目录」对同名唯一顶层目录（含大小写差异）不产生 `Archive/Archive` 套娃
- [ ] 勾选「完成后在 Finder 中显示」：Finder 直接高亮实际产出的顶层目录/文件，而非仅打开父目录

---

## 13. 解压后移到废纸篓（D5）

- [ ] Settings 与解压选项中「全部解压成功后将原压缩包移到废纸篓」默认关闭
- [ ] 全量无冲突解压勾选该项：成功后原压缩包进入废纸篓（可在废纸篓「放回原处」撤销）
- [ ] 分卷压缩包勾选该项：仅参与解压的整组分卷进入废纸篓，同目录无关 `.bak` / `.rev` 保留不动
- [ ] 点击「解压选中」时该开关在 UI 中置灰不可用；遇到文件冲突选择「跳过」时原压缩包保留并弹出提示说明原因

---

## 14. Finder 服务与批量解压（D6）

注册与刷新 Finder 服务缓存（构建后务必执行，确保命中的是当前构建而非旧包）：

```bash
# 1. 注册当前构建到 LaunchServices
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f \
  build/DerivedData/Build/Products/Debug/MacArchiver.app

# 2. 刷新系统 Services 菜单缓存
/System/Library/CoreServices/pbs -update

# 3. 核验 LaunchServices 命中的是本仓库构建路径
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -dump \
  | grep -A 3 "com.wszf.MacArchiver"
```

验收项：
- [ ] Finder 中选中 1 个或多个压缩包右键「服务」可见三项：「MacArchiver：解压到当前文件夹」「MacArchiver：解压到桌面」「MacArchiver：解压到…」
- [ ] Finder 中选中普通 `.txt` / `.png` / 文件夹右键「服务」**不出现**上述三项
- [ ] 冷启动直接通过 Finder 服务解压：仅出现浮动批量进度面板，不残留多余空白主窗口，且不误弹「关于」窗口
- [ ] Finder 多选分卷组（如 `.7z.001` + `.7z.002`）右键解压：只解压一次，不重复建两份目录
- [ ] 选择「解压到…」并在目录选择框点「取消」：直接中止整批且不弹出错误框

---

## 15. 包内按名称搜索/过滤（D7）

- [ ] 在右侧列表获焦时按 `⌘F`（或菜单「编辑 → 查找…」）：光标进入工具栏搜索框，不被 AppKit 表格吞掉
- [ ] 输入中英文子串（不区分大小写）：右侧列表扁平展示当前子树内全部深层匹配项，并附带相对路径提示；左侧目录树仅保留含匹配子项的目录
- [ ] 先选中多个文件再输入搜索词使部分选中项被过滤隐藏：点击「解压选中」仅解压当前可见的选中项
- [ ] 按 `Esc` 或点清空按钮：恢复正常目录层级视图

---

## 16. 嵌套压缩包打开（D8）

- [ ] 打开外层包含内层 `.zip`（或打开 `Tests/Fixtures/sample.cpgz` 并双击内层 `.cpio`）：新窗口打开内层压缩包，状态栏显示「嵌套压缩包」标记
- [ ] 对同一嵌套条目重复双击：前置已有嵌套窗口，不重复创建第二个窗口
- [ ] 在嵌套压缩包窗口中点「解压全部」：默认目标为最外层源包所在目录（**绝不是** `/var/folders/...` 临时目录），且「移到废纸篓」开关置灰禁用
- [ ] 多层嵌套 `A.zip → B.zip → C.zip`：关闭 `A.zip` 窗口后 `B.zip` / `C.zip` 仍可正常浏览与解压；关闭 `B.zip` / `C.zip` 后其对应临时目录被清理
- [ ] 检查「文件 → 打开最近使用」菜单：嵌套临时路径未出现在最近文档列表中

---

## 17. 钥匙串密码记忆（D9）

- [ ] 打开 `Tests/Fixtures/encrypted_headers.7z` 或 `encrypted_zip_aes.zip`：密码弹窗中「记住此压缩包的密码（存入钥匙串）」**默认未勾选**
- [ ] 勾选「记住此压缩包的密码」并输入正确密码（`secret123`），关闭窗口后重新打开（或将文件改名拷贝到另一目录后打开，或通过 Finder 服务批量解压）：自动读取已保存密码无需重复输入
- [ ] 在「MacArchiver → 设置… → 密码管理」点击「清除已保存的压缩包密码」，重新打开同一加密包时恢复为需要手动输入密码
- [ ] 确认日志输出与 `UserDefaults` 中不包含任何明文密码

---

## 18. 隔离属性与时间戳保留（D10）

- [ ] 给测试压缩包打上隔离属性（`xattr -w com.apple.quarantine "0081;674a1234;Safari;" test.zip`）：
  - 正常解压、Finder 服务批量解压、拖出文件到桌面、打开嵌套压缩包后运行 `xattr -l <产出文件>`，均可见继承的 `com.apple.quarantine` 属性
  - 压缩包内的 `.app` 包及其内部可执行文件均继承 `com.apple.quarantine`
- [ ] 对不含隔离属性的本地自建压缩包解压：`xattr -l` 不出现伪造的 `com.apple.quarantine`
- [ ] 解压包含历史时间戳文件的 `.zip` / `.7z` / `.tar.gz`：产出文件修改时间（`mtime`）与打包前原始文件一致（允许 ZIP 2 秒 FAT 精度）

---

## 19. 包内 Quick Look 快速查看（D11）

- [ ] 在右侧文件列表持有焦点、搜索框未聚焦时，选中单个普通文件（如 `.txt` / `.md` / 图片 / PDF）按空格键（或工具栏「快速查看」/ `⌘Y`）：弹出系统 `QLPreviewPanel` 正确渲染文件内容；再次按空格键顺利关闭预览面板
- [ ] 在搜索框输入态按空格键：正常输入空格，不误触发 Quick Look
- [ ] 选中目录按空格键：无反应、不报错
- [ ] 在 GBK / Shift-JIS 编码的 ZIP 中按空格预览中文/日文文件（如 `项目报告.txt` / `表.txt`）：使用解码后的正确扩展名打开对应预览器
- [ ] 预览带 `com.apple.quarantine` 的加密包内文件：弹出密码框或复用已缓存密码，且临时文件继承隔离属性并在关闭预览或关闭窗口后自动清理
