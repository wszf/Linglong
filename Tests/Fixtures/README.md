# 测试夹具说明（Tests/Fixtures）

所有夹具均为小体积合成样本或明确宽松许可的公开开源样本，不含任何用户数据。

| 文件 | 格式 | 来源与许可 | 用途 |
|---|---|---|---|
| `sample.zip` | ZIP | 本地使用官方 `7zz 26.05` 合成（本项目 MIT/自研测试数据） | 列表、全量/选中解压、完整度测试 |
| `sample.7z` | 7z（Solid） | 本地使用官方 `7zz 26.05` 合成（`-ms=on`） | 列表（含空 `Packed Size`）、解压、测试 |
| `sample.tar` | TAR | 本地使用官方 `7zz 26.05` 合成 | 列表、解压、测试 |
| `sample.txt.gz` / `.bz2` / `.xz` | 单文件压缩流 | 本地使用官方 `7zz 26.05` 合成 | 单文件流名称推导与列表/解压 |
| `sample.tar.gz` / `.tar.bz2` / `.tar.xz` | 压缩 TAR | 本地使用官方 `7zz 26.05` 合成（多文件内层 tar） | 五场景管道打到内层 tar 验证 |
| `renamed_archive.tgz` | 压缩 TAR（改名） | `sample.tar.gz` 拷贝改名 | 验证外层与内层 `.tar` 主名不一致时仍可穿透到内层 |
| `sample_rar5_compressed.rar` | **RAR5（真实压缩 `v6:m5:128K`，非 Store）** | 来自 [libarchive](https://github.com/libarchive/libarchive) 官方测试套件 `libarchive/test/test_read_format_rar5_compressed.rar.uu`，BSD-2-Clause 许可 | RAR5 列表与真实解压内容字节断言（内含 `test.bin`，1200 字节，SHA256 `588870a2dade35c2650fbb7898c9a9c7f21fce7c281198604e8d0c9737f2c375`） |
| `sample_rar4.rar` | RAR4 | 来自 [libarchive](https://github.com/libarchive/libarchive) 官方测试套件 `libarchive/test/test_read_format_rar.rar.uu`，BSD-2-Clause 许可 | RAR4 列表（含目录与安全相对符号链接） |
| `encrypted_headers.7z` | 7z（`-mhe=on` 加密头） | 本地使用官方 `7zz 26.05` 合成 | 加密头占位态（C2）与密码浏览/解压（C6）；密码见测试源码常量 |
| `encrypted_zip_aes.zip` | ZIP（AES-256） | 本地使用官方 `7zz 26.05` 合成 | 带密码 ZIP 浏览与解压（C6）；密码见测试源码常量 |
| `malicious_zip_slip.zip` | ZIP（`../../evil.txt`） | 本地 Python `zipfile` 合成 | Zip-Slip 路径穿越预检拦截测试（C3） |
| `malicious_abs_path.tar` | TAR（`/tmp/macarchiver_evil_abs.txt`） | 本地 Python `tarfile` 合成 | 绝对路径预检拦截测试（C3） |
| `malicious_symlink_escape.tar` | TAR（`badlink -> ../../../etc/passwd`） | 本地 Python `tarfile` 合成 | 单条越界符号链接拦截测试（C3） |
| `malicious_two_stage_symlink.tar` | TAR（`Sub -> /tmp` + `sub/authorized_keys`） | 本地 Python `tarfile` 合成 | 两段式符号链接穿越 + APFS 大小写不敏感碰撞拦截测试（C3） |
| `malicious_hardlink_escape.tar` | TAR（`escape_hl -> ../../etc/hosts`） | 本地 Python `tarfile` 合成 | 硬链接路径逃逸拦截测试（C3） |
| `corrupted_truncated.7z` | 截断损坏的 7z | 截断 `sample.7z` 一半生成 | 完整性测试失败断言（C7） |
| `corrupted_truncated.zip` | 截断损坏的 ZIP | 截断 `sample.zip` 一半生成 | 完整性测试失败断言（C7） |
| `corrupted_inner_tar.tar.gz` | 外层 GZIP 完好、内层 TAR 截断损坏的 `.tar.gz` | Python `tarfile` + `gzip` 合成 | 证明压缩 tar 完整性测试穿透至内层 tar，而非仅测外层流（C7） |
