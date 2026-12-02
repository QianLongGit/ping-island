# 工具链自建参考（首次 / 换机时用）

日常发布不读本文——SKILL.md 第 5 步的三项检查全过即可跳过。仅在工具链缺失时按此重建；§6 是已不作为发布通道的构建机备用路径。
§1–§5 的全部路径经 2026-11-22 实机验证（Ubuntu 26.04 x86_64）；§6 的构建机路径没有验证过。

目标布局（SKILL.md 与构建脚本依赖的绝对路径）：

```
~/.local/opt/swift/                          # Swift 6.1 工具链（usr/bin/swift 等）
~/.local/opt/compat-libs/                    # libxml2.so.2 + libicu74 soname 组（LD_LIBRARY_PATH）
~/.local/opt/sqlite-dev/                     # sqlite 注入件全集（modulemap ×2 + 头/库 ×3 套）
~/.swiftpm/swift-sdks/swift-6.1-RELEASE_static-linux-0.0.1.artifactbundle/
```

## §1 Swift 6.1 工具链

Ubuntu 26.04 无官方 tarball，用 24.04 版可直接跑（实测）：

```bash
mkdir -p ~/.local/opt/swift-dl
# URL 模式（以 swift.org 下载页为准）：
#   https://download.swift.org/swift-6.1-release/ubuntu2404/swift-6.1-RELEASE/swift-6.1-RELEASE-ubuntu24.04.tar.gz
# ⚠️ 840MB 级大文件：勿放 /tmp（tmpfs）；勿信单次 curl 的 exit 0——曾出现 gzip EOF 损坏的"假成功"
curl -L -C - --retry 8 --retry-all-errors -o ~/.local/opt/swift-dl/swift.tar.gz "<URL>"
gzip -t ~/.local/opt/swift-dl/swift.tar.gz && echo GZIP_OK     # 解包前先验完整性
tar -C ~/.local/opt -xzf ~/.local/opt/swift-dl/swift.tar.gz && [ ! -e ~/.local/opt/swift ] && mv ~/.local/opt/swift-6.1-RELEASE-ubuntu24.04 ~/.local/opt/swift
~/.local/opt/swift/usr/bin/swift --version   # 预期：Swift version 6.1 (swift-6.1-RELEASE)
```

## §2 兼容库 compat-libs

Ubuntu 26.04 的 soname 比 Swift 6.1 工具链预期的新（libxml2 26.04 是 soname 16，工具链要 .so.2）。从 24.04 deb 抽取：

```bash
mkdir -p ~/.local/opt/compat-libs && cd ~/.local/opt/compat-libs
# libxml2（自 24.04 的 libxml2_2.9.14+dfsg-1.3ubuntu3.10_amd64.deb，手动下载后）：
dpkg -x libxml2_*.deb x/ && cp x/usr/lib/x86_64-linux-gnu/libxml2.so.2 .
# libicu74：目录里现有的 .so.74* 是早先放的；本机实测当前工具链并不缺它们（缺什么以下面的 ldd 输出为准）
```

用法：`export LD_LIBRARY_PATH="$HOME/.local/opt/compat-libs"`（构建脚本已内置）。缺什么以这条命令的输出为准，为空就是齐了（检查对象是真正依赖 libxml2 的那个库；`swift-frontend` 不依赖它，查它会恒为空）：`LD_LIBRARY_PATH=~/.local/opt/compat-libs ldd ~/.local/opt/swift/usr/lib/swift/linux/libFoundationXML.so | grep "not found"`。

## §3 sqlite-dev（glibc 侧 + 源码）

```bash
mkdir -p ~/.local/opt/sqlite-dev && cd ~/.local/opt/sqlite-dev
# ① glibc 头+库（apt download 免 root）：
apt download libsqlite3-dev && dpkg -x libsqlite3-dev_*.deb extracted/
# ② amalgamation 源码（musl 自编用 + musl modulemap 的 header 指向它）：
#   https://sqlite.org/2025/sqlite-amalgamation-3500400.zip → 解压为 sqlite-amalgamation-3500400/
# ③ glibc modulemap（module.modulemap）。heredoc 不加引号，让 $HOME 在写文件时展开：
cat > module.modulemap <<EOF
module SQLite3 [system] {
    header "$HOME/.local/opt/sqlite-dev/extracted/usr/include/sqlite3.h"
    link "sqlite3"
    export *
}
EOF
# ④ musl modulemap（module-musl.modulemap）：
cat > module-musl.modulemap <<EOF
module SQLite3 [system] {
    header "$HOME/.local/opt/sqlite-dev/sqlite-amalgamation-3500400/sqlite3.h"
    link "sqlite3"
    export *
}
EOF
```

⚠️ modulemap 内**只允许 `link` 指令**；`link_directory` 此 clang 不支持。

## §4 静态 SDK（musl 双 arch）

```bash
# 从 swift.org 下载 static-linux SDK 0.0.1 artifactbundle tarball（数百 MB，走 $HOME 勿走 /tmp）
~/.local/opt/swift/usr/bin/swift sdk install ~/.local/opt/swift-dl/swift-6.1-RELEASE_static-linux-0.0.1.artifactbundle.tar.gz
# 装完位于 ~/.swiftpm/swift-sdks/，含双 sysroot：
#   .../swift-linux-musl/musl-1.2.5.sdk/{x86_64,aarch64}/
swift sdk list   # 预期见 swift-6.1-RELEASE_static-linux-0.0.1（本机实测只有这一行）
```

## §5 musl sqlite 静态库自编 + 注入 sysroot

SDK 不带 sqlite，且 **ld.lld 不吃 LIBRARY_PATH**，静态库必须放进 sysroot：

```bash
SDK=~/.swiftpm/swift-sdks/swift-6.1-RELEASE_static-linux-0.0.1.artifactbundle/swift-6.1-RELEASE_static-linux-0.0.1/swift-linux-musl/musl-1.2.5.sdk
SRC=~/.local/opt/sqlite-dev/sqlite-amalgamation-3500400

for arch in x86_64 aarch64; do
  mkdir -p ~/.local/opt/sqlite-dev/musl-$arch && cd ~/.local/opt/sqlite-dev/musl-$arch
  $SDK/$arch/usr/lib/swift_static/clang \
    --target=${arch}-unknown-linux-musl --sysroot="$SDK/$arch" \
    -I"$SRC" -c "$SRC/sqlite3.c" -o sqlite3.o
  ar rcs libsqlite3.a sqlite3.o
  # ⚠️ 关键一步：cp 进 sysroot（swift build 链接期靠 sysroot 找到它）
  cp libsqlite3.a "$SDK/$arch/usr/lib/libsqlite3.a"
done
```

验证：`find ~/.swiftpm/swift-sdks -path "*musl-1.2.5.sdk/*/usr/lib/libsqlite3.a" | wc -l` → **2**（SKILL.md 第 5 步同款检查）。参考大小：x86_64 ≈1.6MB / aarch64 ≈1.55MB。

## 自建完成判据

SKILL.md 第 5 步的三项检查全部通过，且 `ls ~/.local/opt/compat-libs ~/.local/opt/sqlite-dev/*.modulemap` 都有内容，即自建完成，回到主流程。

## §6 构建机备用路径（2026-12-02 起不再是发布通道）

发布已改走 GitHub Actions（SKILL.md 第 3–4 步），日常不需要构建机。只有用户明确要求、且构建机上装好了 Xcode 时才用这条路径。构建机的地址、端口和账号记在本机的项目记忆里，不写进这个会公开的文件；下文的 `<构建机>` 就是 `<用户>@<地址>`，端口由命令里的 `-p`、`-P`、`-e` 给出。Xcode 要登录 Apple ID 才能装，sudo 装不了。

构建机的源码树是单写者串行资源：`rsync --delete` 的时刻必须互斥，有其他任务持机器时等它让出，否则测试会跑在混合状态上（坑位 #9）。

```bash
REPO=/home/ql/Development/Project/my-vibeisland/ping-island
ssh -o BatchMode=yes -o ConnectTimeout=5 <构建机> 'echo SSH_OK && xcodebuild -version'

# ① 同步源码（排除 .git/build/DerivedData，不依赖 git 状态；排除项要保留，DerivedData 是增量缓存）
rsync -az --delete --exclude .git --exclude build --exclude DerivedData \
  -e "ssh -p <端口>" "$REPO/" <构建机>:Development/ping-island/

# ② 出包（约 3 分钟）。styled DMG 的 AppleScript 在无头 SSH 下报 -1712 并自动降级为 plain DMG，属正常（坑位 #8）
ssh <构建机> 'cd ~/Development/ping-island && ./scripts/package-unsigned.sh'

# ③ 拉回本机（放 $HOME，勿放 /tmp）
mkdir -p ~/pi-release-assets && scp -P <端口> \
  "<构建机>:Development/ping-island/releases/unsigned/PingIsland-$VER-release-unsigned.dmg" \
  "<构建机>:Development/ping-island/releases/unsigned/PingIsland-$VER-release-unsigned.zip" \
  ~/pi-release-assets/
sha256sum ~/pi-release-assets/PingIsland-$VER-release-unsigned.{dmg,zip}
```

App 侧的测试命令：`ssh <构建机> 'cd ~/Development/ping-island && xcodebuild test -project PingIsland.xcodeproj -scheme PingIsland -configuration Debug CODE_SIGNING_ALLOWED=NO -only-testing:PingIslandTests'`。Prototype 的全量套件在无头环境会挂，只跑定向：`swift test --package-path Prototype --filter <名字>`。
