# iOS 的 Xcode Cloud 两条流水线（2026-12-11）

本文是操作手册：两套 workflow 怎么配、为什么这么配、日常怎么触发、出问题先看哪。
门禁本身的数字与选测逻辑在 `docs/test-pipeline-handover.md`；本文只讲云端。

---

## 0. 先读结论

- 云端**不加快**本地门禁（`scripts/pre-merge.sh` 实测 158–206 s，其中快照 151–200 s）。
  本地那一步继续在本地跑，不要搬。
- 云端解决两件事：
  1. **快照套件真正生效**。GitHub Actions 的 runner 只有 Xcode 26.6，项目用 Xcode 27，
     那条快照步骤一直是 `continue-on-error`；Xcode Cloud 可选 Xcode 27。
  2. **全量 UI 不再占本机**。152 条 XCUITest 串行 45–60 分钟；云端按测试类并行
     （`DSH-Mizar-CloudUI` scheme），现实时间约 12–18 分钟，compute 消耗仍是 45–60 分钟。
- 工作流本身**不在 git 里**：Apple 只允许从 Xcode 图形界面创建第一个 workflow，
  之后才可以用 ASC API 增删。仓库里能版本化的只有 `ci_scripts/`、scheme 和触发脚本。

---

## 1. 两条 workflow 的配置

在 Xcode 里 `Integrate > Xcode Cloud > Manage Workflows`，或 App Store Connect 的
Xcode Cloud 页。两条都在同一个 product（bundle id `me.shirazu.dshmizar`）下。

> 两条 workflow 现在都已经存在（`ios-snapshots` 在 Xcode 里建，`ios-ui` 用 ASC API 建）。
> 如果被误删，`node scripts/xcode-cloud.mjs setup` 会按本文的配置把它们补回来；
> `setup --dry-run` 只打印差异。workflow 的 ID 不用手抄，脚本按名字找。

### 1.1 `ios-snapshots` — 每个 PR 的快照门禁

| 项 | 值 |
|---|---|
| Environment | Xcode **27.x**（选当前已发布的 27 系列最新版），macOS 默认 |
| Start Condition | **Pull Request Changes**，target branch `main` |
| Actions | 只有 **Test** |
| Platform / Scheme | iOS · `DSH-Mizar-Snapshots` |
| Test 选择 | **Use Scheme Settings** |
| Destination | `iPhone 18 Pro`（与本地录制基准 `Mizar Runs` 同机型），iOS 用该 Xcode 自带版本 |
| Required to Pass | **是** |
| Post-Actions | 无 |
| 自定义环境变量 | 无 |

这条跑的是 `DSH-MizarTests`（310 条快照 + 单测），刻意不跑 UI。

> **2026-12-11 实测：这条目前跑不过，已停用。** 云端 test action 第二阶段没有源码 checkout，
> 而 `SnapshotHarness` / `AppSourceContract` 都用编译期 `#filePath` 从仓库读夹具，于是 118 个
> 用例报 `Missing snapshot reference` / `Could not read *.swift`。编译本身是通过的。
> 修法（把夹具打进测试 bundle）与备选方案见 wiki 词条
> `ios.xcode-cloud-no-checkout-in-test-phase`；修好之前快照仍由本地 `scripts/pre-merge.sh` 负责。

### 1.2 `ios-ui` — 按需全量 UI（不设定时）

| 项 | 值 |
|---|---|
| Environment | Xcode **27.x** |
| Start Condition | **无**（只手动 / API 触发） |
| Actions | 只有 **Test** |
| Platform / Scheme | iOS · **`DSH-Mizar-CloudUI`** |
| Test 选择 | **Use Scheme Settings** |
| Destination | `iPhone 18 Pro`（一分多台由 scheme 的并行设置决定） |
| Required to Pass | **是** |
| Post-Actions | 无 |
| 自定义环境变量 | `MIZAR_CLOUD_MOCKS=1` |

`DSH-Mizar-CloudUI` 是这次新增的共享 scheme：与 `DSH-Mizar` 唯一差别是 UI 测试 target 带
`parallelizable = "YES"`，Xcode 会把**测试类**分发到多台模拟器克隆上。本地脚本继续用
`DSH-Mizar`（串行），所以“这台 Mac 一次只开一台模拟器”的规则不受影响。
改 `DSH-Mizar.xcscheme` 的 target 列表时，记得同步改 `DSH-Mizar-CloudUI.xcscheme`。

**为什么名字里必须有 `ui`**：`ci_scripts/ci_pre_xcodebuild.sh` 靠 `CI_WORKFLOW` 判断要不要
起 21 个 fixture host。名字里没有 `ui` 时请显式设 `MIZAR_CLOUD_MOCKS=1`，否则快照 lane 会
跳过（这是刻意的，别让快照 lane 背 21 个 Node 进程）。

---

## 2. fixture host：这条 lane 最容易坏的地方

UI 套件连的是本机 `127.0.0.1` 上的 `scripts/mock-host.mjs`（每个测试类一对端口，
表在 `DSH-MizarUITests/MockPorts.swift` 的 `// mock-ports:` 行）。本地由 `scripts/ios.sh`
起，云端由 `ci_scripts/ci_pre_xcodebuild.sh` 起：

1. Xcode Cloud 镜像**不带 Node.js**，Homebrew 在、`sudo` 不在 → 脚本用 `brew install node` 装。
2. 仓库里没有 `package-lock.json`，所以用 `npm install`（`npm ci` 会失败）。
3. **test action 两段不在同一台机器上**（build #3 实测）：第二段既没有源码 checkout，也没有
   第一段起过的进程。所以第二段从 `ci_scripts/vendor/` 起 host——那是唯一活到第二段的目录。
   `scripts/sync-ci-vendor.sh` 把 `mock-host.mjs`、它的 `ws` 依赖和端口表镜像过去；
   `pre-merge` 与 pre-xcodebuild 都用 `--check` 卡住不同步的副本。
4. 备用拓扑：把 host 放到另一台机器上（`MOCK_HOST=0.0.0.0 node scripts/mock-host.mjs <port>`），
   在 workflow 的 Environment 里设 `MIZAR_UI_MOCK_HOST=<地址>`。测试侧读到的是
   `TEST_RUNNER_MIZAR_UI_MOCK_HOST`（Xcode Cloud 自动加前缀）。这条路零代码改动。

`scripts/mock-hosts.sh start|status|stop` 可以脱离模拟器单独验证这套东西：

```sh
scripts/mock-hosts.sh start    # 21 个端口全部起好，失败会打印日志尾部
scripts/mock-hosts.sh status
scripts/mock-hosts.sh stop
```

---

## 3. 一次性开通（账号持有人做一次）

1. Xcode > Settings > Accounts 登录一个有 **Admin** 或 **App Manager** 角色的 Apple ID。
   没有这一步 Xcode Cloud 面板不会出现。
2. 打开 `DSH-Mizar.xcodeproj` → `Integrate > Xcode Cloud > Create Workflow`，
   授权 GitHub 仓库 `ShirazuNagisa/DSH-Mizar-iOS`。
3. 按第 1 节建两条 workflow。名称必须一字不差：`ios-snapshots`、`ios-ui`
   （触发脚本按名字找，找不到会列出可用名字）。只想建一次的话，Xcode 里建好第一条后
   直接在终端跑 `node scripts/xcode-cloud.mjs setup`，第二条由它创建；两条都被删了也能这么补。
4. App Store Connect > Users and Access > Integrations > **App Store Connect API**：
   生成一把 key（Admin 权限，Xcode Cloud 需要），记下 **Key ID** 和 **Issuer ID**，
   下载 `.p8` 放到 `~/.appstoreconnect/private_keys/AuthKey_<KEY_ID>.p8`。
5. 写凭据文件（不进 git）：

   ```sh
   mkdir -p ~/.config/dsh-mizar
   cat > ~/.config/dsh-mizar/xcode-cloud.env <<'EOF'
   ASC_ISSUER_ID=<issuer uuid>
   ASC_KEY_ID=<key id>
   ASC_KEY_PATH=/Users/<you>/.appstoreconnect/private_keys/AuthKey_<key id>.p8
   EOF
   chmod 600 ~/.config/dsh-mizar/xcode-cloud.env
   ```

   等价做法是导出同名环境变量；环境变量优先于文件。
6. 自检：

   ```sh
   node scripts/xcode-cloud.mjs doctor     # 应列出 product 和两条 workflow
   node scripts/xcode-cloud.mjs workflows
   ```

---

## 4. 日常：模型/人怎么触发全量 UI

```sh
node scripts/xcode-cloud.mjs ui
```

- 默认在当前分支上触发 `ios-ui`，并**等它结束**；`--no-wait` 只启动。
- 它先做一次“云端会构建哪个提交”的检查：本地 `HEAD` 与 `origin/<branch>` 不一致时**拒绝启动**
  （退出码 2），因为 Xcode Cloud 只构建远端引用，跑一个陈旧的绿色等于没跑。
- 结束后打印失败 action 的 issue 列表（文件:行 + 消息）。
- 退出码就是结论：`0` 成功、`2` 未推送、`3` 失败、`4` 取消、`5` 超时、`1` 参数/凭据/API 错误。

汇报给用户时写清三件事：workflow、build 号、`sourceCommit` 的前 10 位。

**本地例外**：云端不可用（额度用尽、Apple 故障、契约没配好）时，才退回
`scripts/test-select.sh --full`，并在回复里注明这是本地跑的全量、不是云端结果。

---

## 5. 已知限制

- **必须推送到远端**。未提交/未推送的改动跑不了全量 UI。这与“默认只在 main 修改”的
  仓库规则叠加后的实际流程是：提交 → 推送（需要用户同意）→ 触发 → 等结果。
- **额度**：25 compute hours/月 = 1500 分钟。快照 lane 单次约 5–8 分钟；UI lane 单次
  约 45–60 compute 分钟（并行只压现实时间，不打折）。每周一次 UI + 每个 PR 一次快照，约 6–8 小时/月。
- **快照基准与运行时要对得上**：基准录在 `Mizar Runs`（iPhone 18 Pro / **iOS 27.2**），
  workflow 的 destination 是 `iPhone 18 Pro` + `Latest from Selected Xcode`，当前解析到同一版本。
  哪天 Xcode 升到新的 iOS 运行时，先按“设备/系统差异”排查再当成回归。
- **云端快照 lane 暂时不可用**：test action 第二阶段没有源码 checkout，靠 `#filePath` 读夹具的
  快照与 `AppSourceContract` 必然失败（实测 118 个 issue）。见
  `ios.xcode-cloud-no-checkout-in-test-phase`；修法是 build phase 把夹具拷进测试 bundle。
- **产物保留 30 天**，过期的 xcresult 下载不了。
- **归档/TestFlight 不在本文范围**：那条需要 Archive action + 版本号策略，动版本号必须用户明确指示。
- GitHub Actions 的快照步骤**暂时保留**（`continue-on-error`），等云端连续几天稳定后再删；
  在那之前两边各跑一份，消耗是双份的，这是刻意的过渡期。
- 凭据只放 `~/.config/dsh-mizar/xcode-cloud.env` 与 `docs/servers-ssh.md`（工作区规则），
  不进仓库、不进 CI 配置、不进日志。

---

## 6. 第一次运行的验证清单

第一次 `ios-snapshots`：
- [ ] 构建成功，且平台/机型确实是 iPhone 18 Pro
- [ ] 310 条快照全过；若失败，先确认是不是运行时版本差异
- [ ] 失败时 GitHub PR 上能看到 Xcode Cloud 的检查

第一次 `ios-ui`：
- [ ] `ci_pre_xcodebuild` 日志里有 `mock-hosts: all fixture hosts serving`
- [ ] 第二段日志里有 `health-checking hosts started in phase 1`，且没有 `did not survive`
- [ ] 测试确实并行（日志里同时有多台模拟器）
- [ ] 失败时 `issues` 能定位到文件行

任何一项不满足，先看第 2 节，再看 `docs/test-pipeline-handover.md` 的端口表。

---

## 7. 回滚

- 只删本条 lane：在 ASC 里禁用/删除 `ios-snapshots` 或 `ios-ui`，仓库代码不用动
  （`ci_scripts` 对别的 lane 无事发生）。
- 想彻底移除：`git revert` 本次提交（新增 `ci_scripts/`、`scripts/mock-hosts.sh`、
  `scripts/xcode-cloud.mjs`、`DSH-Mizar-CloudUI.xcscheme`）。不影响任何版本号。
