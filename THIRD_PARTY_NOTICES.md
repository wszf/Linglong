# Third-Party Notices / 第三方组件声明

The MIT license in [`LICENSE`](LICENSE) covers only the source code in this repository.
Linglong's release builds also ship the third-party component below, which keeps its own license.

玲珑的源代码使用 MIT 许可。发布包中另附带以下第三方组件，它们各自沿用原有许可。

## 7-Zip (`7zz`)

- Project: 7-Zip by Igor Pavlov — <https://www.7-zip.org/>
- Version: 26.05 (macOS build `7z2605-mac.tar.xz`)
- Source of binary: official release <https://github.com/ip7z/7zip/releases/tag/26.05> (linked from <https://www.7-zip.org/download.html>)
- Integrity: `Scripts/fetch-7zz.sh` verifies the archive's SHA-256
  (`12ef6830317743cfd3f0ab1724bde43fcc270d8b6d8564f8c12c2a2b7f993570`), checks that the binary is arm64, and checks that the RAR codecs are present.
- License: GNU LGPL v2.1 or later for most of the code; BSD 3-clause and BSD 2-clause for some parts; the
  **unRAR license restriction** for the RAR decompression code. The full text ships inside the app at
  `Linglong.app/Contents/Resources/7zip-License.txt`. It is also shown in the app's “关于玲珑 / About” window.
- Corresponding source: <https://www.7-zip.org/download.html> (7-Zip source code package for version 26.05).

How Linglong uses it:

- `7zz` is an **unmodified** official binary. Linglong does not link against it. It sits in `Linglong.app/Contents/Helpers/7zz`
  and runs as a separate child process. You can swap in another build of `7zz` from the same release, which is how the LGPL lets users replace the library.
- The binary is **not committed to this repository**. It is downloaded from the official release at build time.
- The unRAR restriction does not allow using the RAR code to rebuild the proprietary RAR compression algorithm. Linglong only
  *extracts* RAR archives and never creates them.

## Test fixtures

`Tests/Fixtures/sample_rar4.rar` and `Tests/Fixtures/sample_rar5_compressed.rar` come from the
[libarchive](https://github.com/libarchive/libarchive) test suite (BSD 2-clause). See `Tests/Fixtures/README.md`.
