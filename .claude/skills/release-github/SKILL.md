---
name: release-github
description: Use when 用户决定用 GitHub Actions 云端构建来发布 ping-island 新版本（用户说用 GitHub 构建、云端构建、公共 Runner、不用构建机，或输入 /release-github）——从当前代码状态一口气做到 GitHub Release 发布并验证。会做这些事——定版本号、提交并推送 main、手动触发 GitHub Actions（bridge 测试 + App 单测 + 未签名 DMG）、取包校验、Linux bridge 交叉编译（源有变才编，glibc 快验 + musl 双 arch 静态）、按 App 端资产契约打 4 个 zip、创建单 tag GitHub release 并上传 6 个资产、下载链端到端验证、刷新本机 ~/.ping-island 部署、输出安装与复验清单。不需要 Mac 构建机；推送 main 不会自动构建。用户只说发布、发版、出新包、release 而没说用哪种构建时先问一句，用开发构建机的走 release 技能。用户只提到 DMG、musl、打 tag、bridge 编译而没说要发版时不要触发；加载后才发现用户只要其中一环，就只做对应的那一步。
---

# ping-island 一键发版（GitHub Actions 构建）

把**当前代码状态**发布成一个新版本，中间不需要用户再操作。整条链路在本机（Linux）和 GitHub Actions 上完成，不需要 Mac 构建机。

发布通道有两条，每次发版由用户选：用开发构建机的 `release` 技能，和本技能。推送 `main` 不会自动构建，构建只在本技能第 3 步手动触发。bridge 的两个编译脚本沿用 `release` 技能目录下的那一份，不另存副本。

**定版本 → 提交推送 → 云端构建 → 取包校验 → bridge → 发布说明 → tag 与草稿 → 发布与验证 → 本机部署 → 收尾**

全程约 25–35 分钟，其中下载 CI 产物就占 15 分钟左右（坑位 #17）。

**先确认用户要的是什么。** 只有用户明确要发布新版本（发布、发版、出新包、出新版本、打个版本）时才走下面整条链：它的意思是把当前代码状态公开发布，其中的 `git commit`、`git push`、打 tag、创建 release 都在这个授权之内，少一步就发不出去。用户只要其中一环（重编 bridge、只出 DMG、只核对下载链）时，只做对应的那一步，不提交、不推送、不打 tag、不建 release。

授权只覆盖"把当前状态发出去"。预料之外的情况按「两类中止」处理：不绕过校验，不替用户猜，不删已经公开的东西。

每条命令都在新的 shell（zsh）里执行。`VER`、`PREV`、`SHA`、`RUN`、`TAG`、`NOTES` 这些变量不会跨命令保留，用到时按前面已确定的值重新赋值；后文代码块里的 `REPO`、`SKILL`、`DEST` 等都在各自块内重新赋值。

gh 访问 GitHub 偶发 `EOF`（形如 `Get "https://api.github.com/…": EOF`）：隔几秒原样重试一次，不是命令写错。

## 流程总览

| 步骤 | 动作 | 关键验证点 |
|---|---|---|
| 0 | 前置检查 | 在 `main`、gh 可用、工作树里没有不该入库的东西 |
| 1 | 定版本号 | pbxproj 只有一个版本值；自上个版本以来确实有改动 |
| 2 | 提交并推送 | 远端 `main` = 本地 HEAD，记下这个 SHA |
| 3 | 手动触发云端构建 | 触发的是第 2 步的 SHA；该 SHA 的 CI 每一步都 success |
| 4 | 取包并校验 | sha256、arm64、版本号、改动确实进了包、文件清单与上一版一致 |
| 5 | bridge | 源没变：复用并核对摘要；变了：`file` 断言静态链接 |
| 6 | 打包 | 4 个 zip，内层文件名 = 资产名 |
| 7 | 发布说明 | 如实写明验证到了哪一步，没有占位符 |
| 8 | tag 与草稿 | tag 打在验证过的 SHA 上；草稿里 6 个资产、摘要与本地一致 |
| 9 | 发布与验证 | 公开后 `releases/latest` 是本版；公网实下一致 |
| 10 | 本机部署刷新 | 仅 bridge 重编时 |
| 11 | 收尾 | 用户拿到下载链接、装法、复验要点 |

## 两类中止

**技能内自行处理后继续：**

- 云端构建偶发失败（runner 掉线、超时，日志里没有断言失败）：`gh run rerun` 一次。
- 构建期间 `main` 被别的推送推进：`git pull --ff-only` 后从第 1 步重来，新提交可能改了版本号。
- 本机缺上一版的缓存文件（bridge zip、上一版 App zip）：从上一个 release 下载补齐。
- 资产上传中断：原样重跑上传命令，`--clobber` 是幂等的。

**停下问用户，不动手修、不删任何东西：**

- 不在 `main` 分支。
- 工作树里有疑似不该公开或与本次无关的东西。
- 自上个版本以来没有任何改动。
- 版本号的 tag 已存在，但 release 没发完（上次发版中断留下的）。
- 用户指定的版本号已经发过。
- 云端构建是真的失败（断言或编译错误）：修复走正常的开发和审阅流程，不在发版流程里顺手改代码直接推。
- 独立审阅给出必改项；需要审阅却派不出独立上下文，或审阅没有给出裁定。
- 产物校验不符且查不出原因；上传反复失败；发布后验证失败。

## 第 0 步：前置检查

```bash
REPO=/home/ql/Development/Project/my-vibeisland/ping-island
cd "$REPO" && git fetch origin -q    # 不带 --tags：本地的 v0.33.0 是 upstream 的同名 tag，带上会恒定报 would clobber existing tag

git branch --show-current          # 预期 main
gh auth status && echo GH_OK       # 一切 release 操作只在本机跑 gh
git status --short                 # 看看有什么会跟着发出去
git check-ignore -q .superpowers && echo EXCLUDED   # 预期 EXCLUDED：任务文档不会被带进去
```

第 2 步会 `git add -A`，所以把关放在这里。`git status --short` 里出现密钥类文件（`.env`、`credentials*`、`*.p12`、`*.pem`、`.claude/settings.local.json`、`Config/LocalSecrets.xcconfig`）、与本次发布无关的大文件，或明显是别的任务没做完的改动时，停下来问用户。其中只有 `Config/LocalSecrets.xcconfig` 在 `.gitignore` 里，其余 5 类没有任何自动拦截。用户说某项不要提交，就把它加进 `.git/info/exclude` 再继续。没有打印 `EXCLUDED`，同样把 `.superpowers/` 加进 `.git/info/exclude`。

## 第 1 步：定版本号

版本号同时是 tag 名、DMG 名，以及 App 运行时拼出来的 bridge 下载地址里的版本（`releases/download/v<版本>/…`），所以 pbxproj 里的值、打出去的 tag、包里的 `CFBundleShortVersionString` 必须是同一个。

```bash
cd /home/ql/Development/Project/my-vibeisland/ping-island
VER=$(rg -o 'MARKETING_VERSION = [0-9.]+' PingIsland.xcodeproj/project.pbxproj | sort -u | rg -o '[0-9.]+')
# 预期只输出一行；出现多行 = 版本号漂移，先修再继续
PREV=$(gh api repos/QianLongGit/ping-island/releases/latest --jq .tag_name)    # 上一个已发布版本，如 v0.33.11
[ -n "$VER" ] && [ -n "$PREV" ] && echo "VER=$VER PREV=$PREV"    # 看不到这行就停下：gh 偶发 EOF 会让 PREV 为空
git diff --stat "$PREV" HEAD          # 这次要发的内容，第 7 步的亮点从这里来
git diff --quiet "$PREV" HEAD && [ -z "$(git status --short)" ] && echo "STOP: 自 $PREV 以来没有任何改动"
```

打印了 STOP 就停下问用户要发什么，不要发出一个只改了版本号的空版本。

怎么定 `$VER`：

- 用户给了版本号或幅度（如 `0.33.12`、`patch`）：用它。
- 没给，且 `git ls-remote --tags origin "refs/tags/v$VER"` 没有输出：这个版本还没发过，沿用当前值。
- 没给版本号，而 tag 已存在时，看它是不是一个发完的版本：`gh release view "v$VER" -R QianLongGit/ping-island --json isDraft,assets -q '"draft=" + (.isDraft|tostring) + " assets=" + (.assets|length|tostring)'`。结果是 `draft=false assets=6`，说明真的发过了，自动升 patch，并在收尾时告诉用户。结果是草稿、没有 release 或资产不足 6 个，说明是上次发版中断留下的：停下问用户是补发还是作废，不要自行删 tag 或 release，也不要再升一个版本（坑位 #22）。

停下后用户选「补发」时的走法：`SHA=$(git rev-parse "v$VER^{commit}")`，第 3–7 步照常对这个 SHA 做（CI 运行和本机已下载的产物都能复用）；第 8 步跳过建 tag，已经有草稿就跳过 `gh release create`，从上传开始。

需要升版本时（patch 就把最后一段加 1）：

```bash
IFS=. read -r a b c <<< "$VER"; VER="$a.$b.$((c+1))"
sed -i "s/MARKETING_VERSION = [0-9.]*;/MARKETING_VERSION = $VER;/g" PingIsland.xcodeproj/project.pbxproj
rg -n MARKETING_VERSION PingIsland.xcodeproj/project.pbxproj    # 预期恰好 4 处，都是新值
```

`CURRENT_PROJECT_VERSION`（build 号）不用动：本仓库发的是未签名包，不走 Sparkle 自动更新。

## 第 2 步：提交并推送

用户要发版的意思就是把当前工作树发出去，所以未提交的改动在这里一并入库。第 0 步已经确认过里面没有不该公开的东西。

```bash
cd /home/ql/Development/Project/my-vibeisland/ping-island
git add -A
git status --short                      # 最后看一眼即将入库的清单
git commit -m "<概括本次改动>（$VER）"
git push origin main                    # 代理偶发握手失败：隔 15 秒重试，最多 3 次
SHA=$(git rev-parse HEAD)               # 第 8 步的 tag 必须打在它上
[ "$(git ls-remote origin refs/heads/main | cut -f1)" = "$SHA" ] && echo PUSHED
```

必须看到 `PUSHED`。重试循环三次都失败时 shell 不会报错，后面的命令会照常执行，只有这条断言能拦住（坑位 #20）。看不到 `PUSHED` 时：本地落后于远端的话 `git push` 是空操作，断言必然不过，`git pull --ff-only origin main` 后从第 1 步重来；推送三次仍失败就停下报告。

工作树本来就是干净的：只推送还没推的提交，然后进第 3 步。

## 第 3 步：云端构建

`.github/workflows/ci-unsigned.yml` 只手动触发，在 GitHub 托管的 macOS 机器上依次做：bridge 测试 → 定向单测 → `PingIslandTests` 全量 → `./scripts/package-unsigned.sh` 出未签名包 → 上传产物。它只负责构建和测试，不会自己发版；推送 `main` 不会触发它，所以每次发版在这里触发一次。

```bash
# ① 触发。刚推送过就是 --ref main；想先在别的分支上验证，把 --ref 换成那个分支名
gh workflow run ci-unsigned.yml -R QianLongGit/ping-island --ref main

# ② 找到这次运行（触发命令不返回运行编号，等几秒再查）：取 workflow_dispatch 事件里最新的一条，
#    headSha 必须等于第 2 步记下的 $SHA；对不上就隔几秒再查一次，仍对不上则停下报告
gh run list -R QianLongGit/ping-island --workflow ci-unsigned.yml --event workflow_dispatch -L 5 \
  --json databaseId,headSha,status,conclusion,createdAt

# ③ 等它结束（放后台，运行 3–9 分钟；排队通常几秒）
gh run watch "$RUN" -R QianLongGit/ping-island --exit-status

# ④ 看每一步的结论，整体 success 才算这个包通过了测试
gh run view "$RUN" -R QianLongGit/ping-island --json status,conclusion,headSha
gh api repos/QianLongGit/ping-island/actions/runs/"$RUN"/jobs \
  --jq '.jobs[].steps[] | .name + " → " + .conclusion'

# 测试计数：运行日志的 Test summary 步骤会打印，不必等产物下载（产物下载经代理可能要 15 分钟）
gh run view "$RUN" -R QianLongGit/ping-island --log | grep -a -o -E 'tests\.log`: passed=[0-9]+ failed=[0-9]+ skipped=[0-9]+'
```

- 结论是 cancelled：同一个分支上又触发了一次新的运行，后来的会顶掉先前的。回到 ② 看最新那条是不是要发的 SHA。
- 失败：先分清是哪种。测试步骤失败时，失败那一步的日志末尾有 `Failing tests:` 清单和 `failed on` 的用例行（只看 `gh run view --log-failed` 就够；完整日志在产物 `targeted-tests.log`、`full-tests.log` 里）。
  - 清单里没有用例，是 runner 掉线、超时之类的环境问题：`gh run rerun "$RUN" -R QianLongGit/ping-island --failed` 一次再等。
  - 有用例失败，但这次要发的改动没碰 `PingIsland/` 和 `PingIslandTests/`（纯文档、脚本、技能），或是同一个用例在同一棵代码树的上一次运行里通过：多半是计时类用例在负载高的云端机器上偶发（坑位 #23）。重跑一次；同一个用例再失败，或换了一个用例失败，就停下报告，不要连续重跑到绿。
  - 其余真实的测试或编译失败：停下报告。修复走正常的开发和审阅流程，不在发版流程里顺手改代码直接推。
- `$SHA` 已经有 success 的运行、且产物没过期时直接复用，不必重跑（发版中断后重新调用本技能时会遇到）：在 ② 的列表里找 headSha 等于 `$SHA` 的 success 运行，再用 `gh api repos/QianLongGit/ping-island/actions/runs/"$RUN"/artifacts --jq '.artifacts[] | .name + " expired=" + (.expired|tostring)'` 确认产物还在。产物只保留 3 天；没有可用的运行就按 ① 触发。

**独立审阅（需要时，与构建并行）。** 自 `$PREV` 以来 `PingIsland/`、`Prototype/`、`PingIslandTests/` 有代码改动，而这些改动在开发阶段还没有审阅记录时，推送后立刻派一个只读审阅去查这批改动。它与 CI、下载产物同时进行，正常不多花等待时间。

- 范围：`git diff "$PREV" HEAD --stat -- PingIsland/ Prototype/ PingIslandTests/`。只有文档、注释、技能、工作流的改动不需要审。
- 审阅记录怎么找：按 `git log "$PREV"..HEAD --oneline` 里的任务号，找 `.superpowers/sdd/2026-11-21-kero-jump-integration/review-packages/<task>/verdict.md`。对不上任务号的代码改动一律视为未审。
- 审阅者必须是另一个上下文（独立子代理）。自己看一遍不算审阅；派不出子代理就停下向调用方要一个独立审阅。
- 进第 8 步之前拿到裁定：有必改项就停下报告，修复由同一审阅者确认增量，然后重新调用本技能（修复的提交已经在 `main` 上时，也可以从第 3 步继续）；应改项（非必改）记入发布说明的 `## 说明`。拿不到裁定（超时、跑挂）不等于通过。
- 用户明确说这次不审，才跳过，并在发布说明里写明"未经独立审阅"。

坚持这一步的原因：0.33.10 为了赶时间跳过了审阅，带出去的缺陷让宠物失灵了好几天，0.33.11 修的就是它。代价是审在推送之后——出现必改项时会多一轮 CI 和一次下载，且带缺陷的提交已经进了 `main`（没有构建，也没有发布）；`main` 不是发布渠道，这个代价可以接受。

## 第 4 步：取包并校验

```bash
RUN='<runId>'; DEST=~/pi-ci/"$RUN"; mkdir -p "$DEST/releases"    # <runId> 换成第 3 步记下的运行编号
[ "$(git ls-remote origin refs/heads/main | cut -f1)" = "$SHA" ] && echo MAIN_OK   # 下载前再确认一次
ls "$DEST"/releases/unsigned/ 2>/dev/null | grep -q release-safe && echo "STOP: 本机已有安全模式产物，不是正常产物（坑位 #19）"

# 中断后重跑时产物可能已经在本机；下过且完整就跳过，省 15 分钟
if ls "$DEST"/releases/unsigned/PingIsland-$VER-release-unsigned.{dmg,zip} >/dev/null 2>&1 \
   && unzip -tq "$DEST/releases/unsigned/PingIsland-$VER-release-unsigned.zip" >/dev/null 2>&1; then
  echo "已有产物，跳过下载"
else
  gh run download "$RUN" -R QianLongGit/ping-island -n ping-island-unsigned-ci -D "$DEST"
fi
ls "$DEST" "$DEST/releases/unsigned"
# 得到 bridge-tests.log / targeted-tests.log / full-tests.log / package.log
#      与 releases/unsigned/PingIsland-$VER-release-unsigned.{dmg,zip}
```

下载经代理只有约 35KB/s，30MB 要 15 分钟：CI 一结束就接着下，放后台，等待期间做第 5 步、起草第 7 步。看不到 `MAIN_OK`：`main` 已被推进，按第 3 步里 cancelled 的处理重来。

校验逐项做，全部通过才继续；任何一项不符就停下查原因。

```bash
cd ~/pi-ci/$RUN
APP=releases/unsigned; X=extract; mkdir -p "$X"
unzip -tq "$APP/PingIsland-$VER-release-unsigned.zip"          # 预期 No errors detected
unzip -q -o "$APP/PingIsland-$VER-release-unsigned.zip" -d "$X"

# ① 架构：四个 Mach-O 都必须是 arm64
file "$X/Ping Island.app/Contents/MacOS/"*

# ② 版本：必须是本版的 $VER
python3 -I -c "import plistlib,sys; print(plistlib.load(open(sys.argv[1],'rb'))['CFBundleShortVersionString'])" \
  "$X/Ping Island.app/Contents/Info.plist"

# ③ 改动确实进了包：在 Ping Island.debug.dylib 里找本次改动独有的字符串（新增的日志行、方法名）
#    主可执行 Ping Island 只有几十 KB，是壳，App 代码全在 debug.dylib 里（坑位 #13）
grep -a -c "<本次改动独有的字符串>" "$X/Ping Island.app/Contents/MacOS/Ping Island.debug.dylib"

# ④ 完整性：与上一版的 zip 比文件清单，应逐项一致；确有新增或删除的资源时逐个解释清楚
diff <(unzip -Z1 ~/pi-release-assets/PingIsland-${PREV#v}-release-unsigned.zip | sort) \
     <(unzip -Z1 "$APP/PingIsland-$VER-release-unsigned.zip" | sort)

# ⑤ 测试数：记下来，写进发布说明
#    按用例名结尾的 ()' 数，不锚定行首：并行测试的输出偶发把一行的开头截掉，锚定行首会少算
grep -a -c -E "\(\)' passed on " full-tests.log                                # App 单测；把 passed 换成 failed / skipped 再数两次
grep -a -E "Test run with|Executed [0-9]+ tests" bridge-tests.log | tail -n 2   # bridge 测试（旧运行的产物里可能没有这个日志）

# ⑥ 完整性的第二道核对：本机摘要 = CI 出包步骤打印的摘要（下载经代理出过假成功）
diff <(cd ~/pi-ci/"$RUN"/releases/unsigned && shasum -a 256 PingIsland-*.dmg PingIsland-*.zip | LC_ALL=C sort) \
     <(gh run view "$RUN" -R QianLongGit/ping-island --log | grep -oE '[0-9a-f]{64}  releases/unsigned/[^[:space:]]+' \
       | sed 's#  releases/unsigned/#  #' | LC_ALL=C sort) && echo DIGEST_OK    # 预期 DIGEST_OK；gh 报 EOF 就隔几秒重跑
```

- 架构以运行页 Toolchain 步骤里 `uname -m` 的输出为准。runner 换了架构时这里会不同，那就要先想清楚这份包给谁用。
- ③ 得 0 时先换更长的字符串或符号名再试：Swift 会把短字符串内联进代码，查不到不代表没进包（坑位 #6 同理）。
- `package.log` 里应有 `** BUILD SUCCEEDED **`、`valid on disk`、`satisfies its Designated Requirement`。
- `releases/unsigned/` 下若出现 `…-release-safe-unsigned.*`：出包脚本在优化器崩溃时会回退到安全模式并改名。这不是正常产物，停下报告（坑位 #19）。
- DMG 在 Linux 上挂载不了，看不到内部。它和 zip 是同一个 App 经同一个脚本打出来的，第 9 步的公网下载校验是对它的把关。

归档，后面各步都从这里取：

```bash
mkdir -p ~/pi-release-assets
cp ~/pi-ci/$RUN/releases/unsigned/PingIsland-$VER-release-unsigned.{dmg,zip} ~/pi-release-assets/
sha256sum ~/pi-release-assets/PingIsland-$VER-release-unsigned.{dmg,zip}    # 记下两个摘要
```

## 第 5 步：Linux bridge

App 建立远程连接时按 `releases/download/v<运行时版本>/<资产名>` 拉取 bridge，所以每个版本都要带上这 4 个资产；但 bridge 的二进制不必每版重编。

```bash
cd /home/ql/Development/Project/my-vibeisland/ping-island
git diff "$PREV" HEAD --stat -- Prototype/        # 空 = bridge 源没变
```

**源没变**：沿用 `~/pi-bridge-assets/` 里的 4 个 zip，并确认它们就是上一版发出去的那一批。本机不足 4 个时先从上一个 release 补齐，再核对：

```bash
mkdir -p ~/pi-bridge-assets          # 以下几行仅在缺文件时执行；输出写绝对路径，不依赖当前目录
for a in PingIslandBridge-linux-musl-x86_64 PingIslandBridge-linux-x86_64 PingIslandBridge-linux-musl-aarch64 PingIslandBridge-linux-aarch64; do
  curl -fsSL --retry 3 -o ~/pi-bridge-assets/"$a.zip" "https://github.com/QianLongGit/ping-island/releases/download/$PREV/$a.zip"    # -f：地址错时不要把 404 页面存成文件
done

# 两边都是「摘要 文件名」4 行，diff 无输出 = 一致
diff <(sha256sum ~/pi-bridge-assets/*.zip | awk '{n=split($2,a,"/"); print "sha256:" $1, a[n]}' | sort) \
     <(gh api repos/QianLongGit/ping-island/releases/tags/$PREV --jq '.assets[] | .digest + " " + .name' | grep PingIslandBridge | sort)
```

补齐走 Releases 的 CDN（公网直连实测 10MB/s 以上），4 个共约 203MB；比重建整套工具链快得多。源没变，上一版发出去的二进制就是这一版要的。

**源变了**：先确认本机工具链，缺了按 `references/toolchain-setup.md` 重建。

```bash
~/.local/opt/swift/usr/bin/swift --version          # 预期 Swift 6.1 RELEASE
ls ~/.swiftpm/swift-sdks/                            # 预期 swift-6.1-RELEASE_static-linux-0.0.1.artifactbundle
find ~/.swiftpm/swift-sdks -path "*musl-1.2.5.sdk/*/usr/lib/libsqlite3.a" | wc -l   # 预期 2（双 arch 各一）
```

bridge 依赖 SQLite3，而本机没有 libsqlite3-dev、musl SDK 也不带 sqlite。技能脚本用外部 modulemap（含 `link "sqlite3"`）、`-Xcc -fmodule-map-file`、以及 LIBRARY_PATH 和 sysroot 里的静态库来解决（细节见 `references/toolchain-setup.md` §3–§5）。`-Xclang-linker` 参数组与 SwiftPM ArgumentParser 冲突（坑位 #1），不要用。

```bash
# 编译脚本与构建机版 release 技能共用同一份（同一个 bridge 不该有两套脚本）
SKILL=/home/ql/Development/Project/my-vibeisland/ping-island/.claude/skills/release
# 每个脚本末行都应是 EXIT_0；出现别的退出码见坑位 #1、#2

# 可选：glibc 动态版约 16 秒编完，只为在交叉编译前先发现编译错误；不可分发
bash "$SKILL/scripts/build-bridge.sh"

# 分发用：musl 真静态版，双 arch，各约 141-148MB（带 debug_info，对齐官方发行形态）
bash "$SKILL/scripts/build-bridge-musl.sh" x86_64
bash "$SKILL/scripts/build-bridge-musl.sh" aarch64

REPO=/home/ql/Development/Project/my-vibeisland/ping-island
file "$REPO/Prototype/.build/x86_64-swift-linux-musl/release/PingIslandBridge"    # 预期 ...x86-64 ... statically linked
file "$REPO/Prototype/.build/aarch64-swift-linux-musl/release/PingIslandBridge"   # 预期 ...ARM aarch64 ... statically linked
```

产物在 `Prototype/.build/<arch>-swift-linux-musl/release/PingIslandBridge`。功能是否在，以第 9 步的运行时冒烟为准，不要用 `grep`/`strings` 查二进制（坑位 #6）。

## 第 6 步：打包 4 个 bridge zip

App 端的消费逻辑把资产名和内层文件名定死了，都在 `PingIsland/Services/Remote/RemoteConnectorManager.swift`：

- `normalizedLinuxBridgeArchitecture`：arm64 会规范化为 aarch64，arch ∈ {x86_64, aarch64}；
- `remoteLinuxBridgeBinaryAssetName` / `remoteLinuxBridgeLegacyBinaryAssetName`：主选 `PingIslandBridge-linux-musl-<arch>`，legacy 兜底 `PingIslandBridge-linux-<arch>`；
- `extractedBinaryURL(named:inside:)`：解压后按 `lastPathComponent == <资产名>` 精确匹配内层文件名；
- `downloadLinuxBridge(for:)` 里的 `releaseURLString`：下载 URL = `releases/download/v<运行时版本>/<资产名>`。

只有 bridge 重编过才需要重新打包：

```bash
REPO=/home/ql/Development/Project/my-vibeisland/ping-island
STAGE=~/pi-bridge-assets    # 必须在 $HOME 下，勿用 /tmp（坑位 #3）
mkdir -p "$STAGE" && cd "$STAGE"

# 4 个资产 = 2 arch × (musl 主名 + legacy 兜底名)；内层文件名 = zip 名去 .zip；顶层单文件无目录前缀
for arch in x86_64 aarch64; do
  for stem in "PingIslandBridge-linux-musl-$arch" "PingIslandBridge-linux-$arch"; do
    cp "$REPO/Prototype/.build/${arch}-swift-linux-musl/release/PingIslandBridge" "$stem"
    zip -j "$stem.zip" "$stem"
  done
done

# 验证：内层名精确匹配 + 顶层单文件 + 记录 sha256（发布记录的唯一事实源）
for z in *.zip; do unzip -l "$z"; done
sha256sum *.zip
```

验证点：每个 zip 列表恰 1 个条目、文件名 = zip 名去后缀；同 arch 的 musl 名与 legacy 名内层二进制逐字节相同（`cmp` 为 0）。两个 zip 的 sha256 不相同——zip 归档内记录了文件名，双名分发必然如此，不是打包错误。

sha256 以最终上传集为唯一事实源：中间产物或旧报告里的 sha 表可能过时（曾有一轮被旧的动态版 sha 表误导），不一致时以实际推上 release 的资产为准（坑位 #10）。

## 第 7 步：发布说明

写到 `~/pi-release-notes-${VER//./}.md`（如 `pi-release-notes-03312.md`）。它是给使用者看的说明，也是这次发布的验证记录。骨架：

```markdown
## 亮点

### <改动主题>

- 现象、原因、修复，写成使用者看得懂的话

## 资产

| 文件 | 用途 |
|---|---|
| `PingIsland-<版本>-release-unsigned.dmg` | Mac 安装包 |
| `PingIsland-<版本>-release-unsigned.zip` | Mac 压缩包 |
| `PingIslandBridge-linux-musl-x86_64.zip` / `PingIslandBridge-linux-x86_64.zip` | Linux 远程桥接（x86_64，App 自动部署用） |
| `PingIslandBridge-linux-musl-aarch64.zip` / `PingIslandBridge-linux-aarch64.zip` | Linux 远程桥接（arm64，App 自动部署用） |

## 升级提示

- 安装包仅支持 Apple Silicon（arm64）；ad-hoc 签名、未公证：首次打开若被拦截，在终端执行 `xattr -dr com.apple.quarantine "/Applications/Ping Island.app"`

## 说明

- 验证情况：CI 测试通过数、是否经过独立审阅
- 没有在真机上验证的部分
- 已知限制
```

- `## 亮点`：按改动分成几个 `###` 小节，每节讲清"现象 → 原因 → 修复"。素材来自第 1 步的 `git diff --stat`、`git log $PREV..HEAD --oneline` 和这次会话里掌握的情况。
- `## 资产`：bridge 没重编就加一句"四个 Linux 桥接包与 `<写上一个版本号>` 相同"。
- `## 升级提示`：只有 hook 模板所在的 `PingIsland/Services/Hooks/HookInstaller.swift` 变了（`git diff --stat "$PREV" HEAD -- PingIsland/Services/Hooks/HookInstaller.swift` 有输出）才加一条"在 设置 → 集成 里重装一次 Claude hook"。代码上 App 每次非测试启动都会按当前模板重建受管的 hook 条目（`HookInstaller.installIfNeeded` → `updateHooks`），这条提示多半是多余的；但出现过装了新版、新环境变量不生效、重装后才好的情况，原因没查明（坑位 #11），提示成本很低，照加。远端 Linux 机器上已装的 hook 同理。
- `## 说明`：如实写验证到了哪一步。没验证的就写没验证，不写"已修复"。措辞要克制的原因：0.33.7 的发布说明把一个空修复写成了"已修复"，用户照着去验，白费了一轮。

写完检查没有留下占位符，有命中就改完再进第 8 步：

```bash
NOTES=~/pi-release-notes-${VER//./}.md
grep -nE '<[^<>]+>|__[A-Za-z]|TODO|TBD|待填' "$NOTES"     # 必须无输出；尖括号占位符中英文都查
```

## 第 8 步：tag 与草稿 release

前提：第 3–5 步全部通过，审阅裁定为 APPROVE（如果需要审），第 7 步的占位符检查无输出。补发（第 1 步里中断后的续发）时跳过建 tag，已经有草稿就跳过 `gh release create`，从上传开始。tag 打在第 2 步记下的 `$SHA` 上，也就是 CI 验证过的那个提交；发布之后进的文档类修正放在后续提交里，不要重打 tag。

每个 gh 命令都带 `-R QianLongGit/ping-island`。这个 clone 有两个远端（origin = 自己的仓库，upstream = 官方），不指定时 gh 可能解析到 `upstream`：轻则验证对错仓库，重则把 release 建到官方仓库上。本机虽已 `gh repo set-default QianLongGit/ping-island`，命令里仍显式带上。

单 tag（2026-11-22 用户裁定：重复 tag 让旁观者困惑）：只发 `v<精确版本>`，它同时是 App 拉取 bridge 的真实路径和人类下载入口；不再建 `v<版本>-kero.1` 之类的变体 tag。

release 先建成**草稿**，资产传齐并核对后再公开。草稿不会被 `releases/latest` 和 `releases/download/…` 提供，所以不会出现"release 已经公开、资产却只有一半"的窗口。

```bash
cd /home/ql/Development/Project/my-vibeisland/ping-island
TAG="v$VER"
git tag -l "$TAG"                                             # 必须无输出：本地没有同名残留 tag
[ "$(git ls-remote origin refs/heads/main | cut -f1)" = "$SHA" ] && echo MAIN_OK   # 打 tag 前再确认一次

git tag "$TAG" "$SHA"
git push origin "$TAG"                                        # 隔 15 秒重试，最多 3 次
git ls-remote --tags origin "refs/tags/$TAG"                  # 必须能看到，且指向 $SHA

gh release create "$TAG" -R QianLongGit/ping-island --draft --title "PingIsland $TAG" --notes-file "$NOTES"
```

```bash
# 约 232MB（Mac 包 29MB + bridge 203MB），经代理 1–2 分钟；放后台并等它结束。中断了就原样重跑这一条
gh release upload "$TAG" -R QianLongGit/ping-island --clobber \
  ~/pi-release-assets/PingIsland-$VER-release-unsigned.dmg \
  ~/pi-release-assets/PingIsland-$VER-release-unsigned.zip \
  ~/pi-bridge-assets/PingIslandBridge-linux-musl-x86_64.zip \
  ~/pi-bridge-assets/PingIslandBridge-linux-x86_64.zip \
  ~/pi-bridge-assets/PingIslandBridge-linux-musl-aarch64.zip \
  ~/pi-bridge-assets/PingIslandBridge-linux-aarch64.zip

# 草稿阶段核对：6 个资产，GitHub 侧 digest 与本地 sha256 逐个一致
# 草稿用 release view 取；releases/tags/<tag> 端点看不到草稿（坑位 #21）
gh release view "$TAG" -R QianLongGit/ping-island --json isDraft,assets \
  -q '"draft=" + (.isDraft|tostring), (.assets[] | .name + " " + (.size|tostring) + " " + (.digest // "no-digest"))'
sha256sum ~/pi-release-assets/PingIsland-$VER-release-unsigned.{dmg,zip} ~/pi-bridge-assets/*.zip
```

tag 推上去后，上游的 `release-packages.yml` 会变红：它依赖签名 secrets，本仓库没有，历次版本都这样，与本次发布无关（坑位 #15）。

## 第 9 步：发布与验证

```bash
gh release edit "$TAG" -R QianLongGit/ping-island --draft=false         # 公开；此后它就是 releases/latest
gh api repos/QianLongGit/ping-island/releases/latest --jq .tag_name     # 预期 $TAG（gh release view 没有 isLatest 字段，坑位 #16）

# 下载链端到端：公网实下 DMG，sha256 与本地一致（Releases 的 CDN 实测 10MB/s 以上，比 Actions 产物存储快得多）
mkdir -p ~/pi-verify-$VER && cd ~/pi-verify-$VER
curl -sL --retry 3 -o PingIsland-$VER-release-unsigned.dmg \
  "https://github.com/QianLongGit/ping-island/releases/download/$TAG/PingIsland-$VER-release-unsigned.dmg"
sha256sum PingIsland-$VER-release-unsigned.dmg ~/pi-release-assets/PingIsland-$VER-release-unsigned.dmg

# 4 个 bridge 资产的下载地址都要通（逐行 200）
for a in PingIslandBridge-linux-musl-x86_64 PingIslandBridge-linux-x86_64 PingIslandBridge-linux-musl-aarch64 PingIslandBridge-linux-aarch64; do
  curl -sIL -o /dev/null -w "$a %{http_code}\n" "https://github.com/QianLongGit/ping-island/releases/download/$TAG/$a.zip"
done
```

bridge 重编过时再加两项：实下两个主名 bridge zip 并比对 sha256（地址同上，把 `.zip` 前的名字换掉），以及运行冒烟——它起一个 unix socket 监听，让 bridge 跑两次，检查出站 JSON 里的终端识别：

```bash
bash /home/ql/Development/Project/my-vibeisland/ping-island/.claude/skills/release-github/scripts/smoke-bridge.sh
# 预期最后一行 SMOKE_OK，退出码 0
```

脚本检查两组：`KERO_PANE` 存在且 `TERM_PROGRAM=ghostty` 时必须识别为 kero（出站 JSON 的 `metadata` 里 `"terminal_program":"kero"`、`"terminal_bundle_id":"sh.kero"`）；剥掉 `KERO_PANE` 后必须保持 ghostty。对照组要显式 `env -u KERO_PANE`，因为测试 shell 自身可能跑在 kero 里（坑位 #7）；bridge 必须带 `--source` 参数（坑位 #12）。

验证不通过时 release 已经公开。不要自行 `gh release delete` 或删 tag：带着失败项和证据向用户报告，由用户决定重传（`gh release upload --clobber`）还是回滚。

## 第 10 步：本机部署刷新（仅 bridge 重编过时）

```bash
REPO=/home/ql/Development/Project/my-vibeisland/ping-island
mkdir -p ~/.ping-island/bin
# 只替换二进制，保留同目录的 wrapper 脚本 ping-island-bridge（它设置 PING_ISLAND_BRIDGE_CONFIG）
cp "$REPO/Prototype/.build/x86_64-swift-linux-musl/release/PingIslandBridge" \
   ~/.ping-island/bin/PingIslandBridge
chmod 755 ~/.ping-island/bin/PingIslandBridge
file ~/.ping-island/bin/PingIslandBridge    # 预期 statically linked（动态版 = 误部署）
```

Mac 侧可选的防回退 override：`~/.ping-island/custom-bridges/PingIslandBridge-linux-musl-x86_64`，App 优先取它、跳过 release 下载（`remoteLinuxBridgeOverrideURL`）。hook 每次事件都 exec 新的 bridge 进程，没有常驻进程，替换后不用重启。

## 第 11 步：收尾

向用户报告，按这个顺序：

1. **版本与链接**：发布页 `https://github.com/QianLongGit/ping-island/releases/tag/$TAG`，DMG 直链 `https://github.com/QianLongGit/ping-island/releases/download/$TAG/PingIsland-$VER-release-unsigned.dmg`。版本号是自动升的，在这里说明。
2. **这次改了什么**：一两句。
3. **验证到了哪一步、没验证什么**：CI 测试数、审阅情况、未真机验证的部分。有中途重跑或人工介入（比如重跑过 CI）也一并说。
4. **安装**：被拦截时执行 `xattr -dr com.apple.quarantine "/Applications/Ping Island.app"`；只在 hook 模板变了时提醒重装 hook。
5. **复验要点**：针对本次改动给 2–3 条具体的操作和预期现象。
6. **已知限制**。

然后把这次发布追加到 `.superpowers/sdd/2026-11-21-kero-jump-integration/progress.md`（存在时），并更新项目记忆里的当前状态（本机在 `/home/ql/.claude/projects/-home-ql-Development-Project-my-vibeisland/memory/kero-island-project.md`）。

## 常见错误速查表

| # | 症状 | 根因 | 解法 |
|---|---|---|---|
| 1 | `swift build` EXIT_64 `Missing value for '-c'` | 用了 `-Xclang-linker` 参数组，与 ArgumentParser 冲突 | 不用该参数组；技能脚本已用 modulemap `link` 指令 + LIBRARY_PATH / sysroot cp 解决（第 5 步） |
| 2 | musl 链接报找不到 `-lsqlite3` | ld.lld 不吃 LIBRARY_PATH | 把 `libsqlite3.a` cp 进 SDK sysroot `usr/lib/`（toolchain-setup.md §5） |
| 3 | 命令挂死 / 输出捕获失败 / `EDQUOT` | `/tmp` 是 tmpfs（实测 5.7G、可用 3.3G，随机器变），大文件堆满 | 大文件操作一律走 `$HOME` |
| 4 | zip 上传后 App 远端装不上 / 解压失败 | 内层文件名 ≠ 资产名，或 zip 内带目录前缀 | 内层名 = zip 名去 `.zip`，用 `zip -j` 顶层单文件（第 6 步） |
| 5 | 远端机器一直用旧 bridge | 缺 `v<精确版本>` tag，或 App 版本与 tag 不一致 | tag 名 = App 运行时版本精确拼接（第 1、8 步） |
| 6 | 产物 `grep KERO_PANE` 0 命中 | Swift SmallString 内联 | 非缺陷；以运行时冒烟为准（第 9 步） |
| 7 | 冒烟对照组误报 kero | 测试 shell 自身运行在 kero，env 泄漏 | 对照组显式 `env -u KERO_PANE`，脚本已内置（第 9 步） |
| 10 | 不同记录里同一资产 sha256 不一致 | 中间产物过时（旧的动态版曾被误打包） | 以最终上传集为唯一事实源，重算 `sha256sum`（第 6 步） |
| 11 | 用户装了新 DMG 但新环境变量不生效 | 原因没查明。代码上每次启动都会按当前模板重建受管条目（`HookInstaller.installIfNeeded` → `updateHooks`），真机没验证过 | hook 模板变了就提醒重装（第 7、11 步） |
| 12 | 冒烟时 bridge 报 `BridgeError error 0`、listener 零连接 | 缺 `--source <provider>` 参数（error 0 = invalidArguments，非连接错误） | 冒烟脚本已带 `--source claude`（第 9 步） |
| 13 | CI 产物里查标记串 0 命中，以为修复没进包 | 查的是 `Contents/MacOS/Ping Island`——几十 KB 的壳；App 代码在 `Ping Island.debug.dylib` | 到 `Ping Island.debug.dylib` 里查（第 4 步） |
| 14 | CI 日志里找不到 `Executed N tests` | Xcode 26 的 xcodebuild 输出格式变了 | 数 `…()' passed on` 行，不锚定行首（第 3、4 步） |
| 15 | tag 推上去后 `release-packages.yml` 是红的 | 上游的正式发布工作流依赖签名 secrets，本仓库没有 | 历次版本都如此，忽略；人工上传的 6 个资产才是发布内容 |
| 16 | `gh release view --json isLatest` 报 Unknown JSON field | 没有这个字段 | 用 `gh api repos/QianLongGit/ping-island/releases/latest --jq .tag_name`（第 9 步） |
| 17 | Actions 产物下载极慢 | 经代理到 Actions 产物存储只有约 35KB/s | CI 一结束就接着下，放后台，同时做第 5 步；Releases 的 CDN 快得多 |
| 18 | 想复用旧运行，产物却不在了 | Actions 产物只保留 3 天 | 用 `gh workflow run ci-unsigned.yml --ref main` 重跑（第 3 步） |
| 19 | 产物名是 `…-release-safe-unsigned.*` | 出包时优化器崩溃，脚本回退到安全模式并改名 | 不是正常产物，停下报告（第 4 步） |
| 20 | push 重试 3 次都失败，后面的命令照常执行 | `for … do cmd && break; sleep 15; done` 的退出码是 sleep 的 0 | 每次推送后用 `git ls-remote` 断言远端 = 本地（第 2、8 步） |
| 21 | 草稿 release 用 `releases/tags/<tag>` 取不到 | 该端点只返回已公开的 release | 草稿阶段用 `gh release view <tag> --json isDraft,assets`（第 8 步） |
| 22 | 中断后重跑，版本号又被升了一级 | 把上次中断留下的 tag 当成"已发过" | 先看该 tag 的 release 是否发完；没发完就停下问用户（第 1 步） |
| 23 | 云端构建偶发失败在某个计时类用例上 | 用例用固定睡眠等事情发生（150ms 一类的窗口），负载高的 runner 上定时器和低优先级任务都会晚到；xcodebuild 的标准输出里只有用例名，看不到是哪条断言 | 新写的用例：正向前置条件用轮询等待，固定睡眠只用于否定断言；发版时按第 3 步分清偶发与真失败，重跑最多一次 |

编号 8、9 是构建机出包时的坑（AppleScript -1712、rsync 互斥），属于 `release` 技能，这里编号保留不复用。

## 交叉引用

- 环境自建（首次 / 换机）：本技能目录下的 `references/toolchain-setup.md`。构建机的路径不在这个技能里，用开发构建机发版走 `release` 技能
- 编译脚本：`.claude/skills/release/scripts/build-bridge.sh`（glibc）、`.claude/skills/release/scripts/build-bridge-musl.sh`（musl 双 arch），与 `release` 技能共用；冒烟脚本：本技能目录下的 `scripts/smoke-bridge.sh`；出包用的 `scripts/package-unsigned.sh` 在仓库根的 `scripts/` 下，是另一个目录
- 云端构建工作流：`.github/workflows/ci-unsigned.yml`；出包脚本：`scripts/package-unsigned.sh`
- 历史实战记录：`.superpowers/sdd/2026-11-21-kero-jump-integration/`（progress.md 账本、task-fork-release-report.md 仓库/资产约定）
- App 端消费源码：`PingIsland/Services/Remote/RemoteConnectorManager.swift`（`normalizedLinuxBridgeArchitecture`、`remoteLinuxBridgeBinaryAssetName`、`remoteLinuxBridgeOverrideURL`、`downloadLinuxBridge(for:)`、`extractedBinaryURL(named:inside:)`）
