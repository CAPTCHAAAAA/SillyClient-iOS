# SillyClient 工作树规约：iOS 主力发布加固与 NodeMobile 运行时守护 (Release Hardening iOS)

## 2026-12-13 1.15.6 Build 57 三端同步与构建验收

共享前端 `8fbb7ab` 已同步。[Xcode Run 49085171950](https://github.com/CAPTCHAAAAA/SillyClient-iOS/actions/runs/49085171950) 对快照 `4ea6b514f5338f6c85eae031beba029fd73c42bf` 完成 arm64 归档、Swift 52 组及模拟器 24 阶段验证。前端 130 项通过，Node 126 项通过、2 项跳过。未做真机或 UI 交互验证。

`SillyClient-iOS-v1.15.6-unsigned.ipa`（194,290,514 字节）与云端 SHA-256 `b4be5cb4dd7b2e5ecc465d67ef638b66d7de83cbbd8f76f079b3720021eef9b5` 一致，32 个前端文件逐一核对通过。回执位于 `Local/evidence/releases/v1.15.6-frontend-8fbb7ab/ios/`。

## 2026-12-12 1.15.6 Build 57 本地修改

本地启动临时连接失败最多重试三次，目录及授权查询移出主线程，扫描复用注册表快照。前端已同步。前端 130 项通过，Node 原生契约测试 126 通过、2 跳过。未运行 Xcode、模拟器或真机。

> **[LTS 核心工作树]** 本文档为该工作树的自包含边界与记录中枢。本树所有进行中改动、调试日志与设计草稿就地记录在此，严禁向中央本地目录散落碎片文档。

## 2026-12-08 iOS v1.15.5 (Build 56) 同版运行壳原地升级（`#24`）、`maxOldSpaceSizeMb` 白名单、仅清缓存安全刷新与前端同步完成发布

- **修复与同步内容**：
  - `IOSInstanceStore.swift`：针对 `#24`（从 `v1.15.4` 之前升级后旧实例因 `ios-loader.mjs` 字节差异被拒启），新增 `upgradeRuntimeShellInPlace` 在 `actual == pinned`（同版 SillyTavern）时原地原子更新 `ios-loader.mjs`、`patch-sillytavern.mjs`、`src/jimp.js`、`src/middleware/webpack-serve.js` 及纯 JS Git 桥接文件（任意写入失败全量回滚），完整保留 `data/`、`config.yaml`、第三方扩展与 `plugins/`；`updateConfig` 白名单新增并校验 `maxOldSpaceSizeMb`（`0` 或 `512...16384` 整数，绝不写入 `config.yaml`）。
  - `TavernViewController.swift` & `TarvenEnvPlugin.swift`（`native-src/` 与 `ios/App/App/` 字节一致）：`reloadTavern(ignoreCache:)` 强刷仅清理 `WKWebsiteDataTypeDiskCache` / `WKWebsiteDataTypeMemoryCache` 后执行 `reloadFromOrigin()`，绝不触碰 `LocalStorage` / `IndexedDB` / `Cookies`；无已打开酒馆页面时安全返回 `{ success: false, reloaded: false, reason: "no-tavern-open" }` 而不抛错。
  - 通用前端同步 `common-frontend` `989b053` + `483a85b`（含 `#25` 新手引导 `capacitor://` `postMessage` 与 `inert` 修复、未开酒馆刷新按钮禁用与非错误态、不覆写临时端口等），版本统一升至 `1.15.5`（Build `56`）；`IOSNativeTests.swift` 新增第 50 组原生沙盒回归测试（`nativeFixtureGroups = 50`）。
- **本机与 GitHub Xcode CI 验证**：本机 `tests/ios-*.test.mjs`（125/125）、前端 `tests/*.test.cjs`（129/129）、`tsc --noEmit`、`vite build` 全通；提交 `47096dc` 触发 `macos-15` Run `48071898209`（`16m43s`）全绿：Node 18.20.4 无 WASM 实启、arm64 Release Archive、未签名 IPA、Swift 原生测试 **50/50** 组、Hosted Simulator **24/24** 阶段全过。
- **成品验真与归档**：归档于 `Local/artifacts/v1.15.5/SillyClient-iOS-v1.15.5-unsigned.ipa`（`194,282,960` 字节，SHA-256 `845df72fb7ccd958f8d949e5ac715dc19d93e2b2982326fe2e5a67876e0ad324`，与 CI `ipa-sha256.txt` 一致）；ZIP `23,725` 条目 CRC、`1.15.5 / Build 56 / com.sillyclient.ios`、arm64 `SillyClientCore` 符号、`ios-loader.mjs` 与 28 项前端资产逐字节一致及零 `DevDebugOverlay` 残留全部核验通过（证据：`Local/evidence/v1.15.5-release/ios-package-audit-48071898209.json`）。`uiInteractionTested: false`、`physicalDeviceTested: false`。

## 2026-11-27 iOS v1.15.4 (Build 55) 背景图 Intl/Jimp 修复、预制扩展与纯 JS Git 桥接及前端同步验证就绪（待用户敲板发布）

- **问题根因**：
  1. **iOS 背景图列表空白（初始图与新导入图均不显示、无法选择，但文件已在目录中）**：IPA 内 `NodeMobile.framework` 编译参数为 `v8_enable_i18n_support: 0`（`--without-intl`），运行期 `globalThis.Intl` 未定义；SillyTavern `1.19.0` 的 `POST /api/backgrounds/all` 调用 `getImages()` → `src/util.js:706` 执行 `files.sort(Intl.Collator().compare)` 直接抛出 `ReferenceError: Intl is not defined` 返回 HTTP 500（`stable-diffusion.js:26` 同源），而 `/api/backgrounds/upload` 不调用 `getImages()` 故上传成功但列表永空；同时 `src/jimp.js` 写死 WASM 解码器，无 WebAssembly 下缩略图与主色计算全败（纯 JS 解码 8K 壁纸还会峰值飙升 +467 MB）。
  2. **预设安装插件失败与酒馆内扩展更新断链**：原镜像池中 `ghfast.top`（SSL EOF）与 `ghproxy.net`（HTTP 403）已失效，且 `IOSPinnedDownload` 缺 `Accept-Encoding: identity`、无粘性镜像记忆、无重试清理、单源超时 `45s` / 大包总时限 `90s` 失衡、无下载进度上报、`validateManifest` 缺版本/兼容性/数组入口校验、已存在目录未校验 `manifest.json`、`catalog.json` 缺 `displayName` 且未写 `.git/` 元数据；酒馆内部扩展检查/更新全走 `simple-git` 但在 iOS 无系统 `git` 二进制，且 `Module.register` 对 `Worker` 线程与 CJS 无效。
- **修复与同步内容**：
  - `ios-loader.mjs`：注入纯 JS `Intl.Collator`（兼容无 `new` 直接调用及 `numeric`/`sensitivity`/`ignorePunctuation`）与 `DateTimeFormat` / `NumberFormat` 兜底；
  - `patch-sillytavern.mjs`：新增幂等步骤 `7b`（无 WASM 时 `src/jimp.js` 切换已内置纯 JS `@jimp/js-png` 与带 `maxResolutionInMP: 16, maxMemoryUsageInMB: 128` 保护的 `@jimp/js-jpeg`）与 `7c`（包入口直插 `node_modules/.sillyclient-ios-git-bridge.cjs` + 原始 `isomorphic-git/http/node` 备份至 `node_modules/.sillyclient-ios-git-http-orig.cjs` 避开 `package.json` `exports` 拦截，统一覆盖 Main/`Worker` 与 ESM/CJS 的 `simple-git` 与 `isomorphic-git/http/node` 多镜像回退及 `pull()`/`checkout()` 孤儿文件与空目录清理）；
  - `IOSPreinstaller.swift`、`IOSInstanceStore.swift`、`TarvenEnvPlugin.swift`（两份同步）、`catalog.json`：换用实测可用的 6 源镜像池（`gh-proxy.com`、`gh-proxy.org`、`direct`、`edgeone.gh-proxy.com`、`ghproxy.vip`、`v6.gh-proxy.org`）与粘性优先记忆、补齐 `Accept-Encoding: identity`（含重定向）、调整超时 `20s / 180s`、镜像循环内完成 SHA-256 校验与重试清场、贯通 `onProgress` 进度回调、补全 `validateManifest`/`requireCompatible`（支持 `[String]` 入口与版本/兼容性校验）、严格保护半残目录、写入 `.git/` 元数据、对齐 `catalog.json` `displayName`；
  - 通用前端同步 `common-frontend` `40436b2`（全站 `--motion-hover: 500ms` 悬停过渡统一与控制岛硬切修复，完整保留 iOS 原生适配），版本统一升至 `1.15.4`（Build `55`）；补齐 `ios-runtime.test.mjs`、`ios-ci.test.mjs` 与 `IOSNativeTests.swift` 回归测试。
- **本机与 GitHub Xcode CI 验证**：本机 `node --test tests/ios-*.test.mjs`（124/124）、`verify-ios-cloud.mjs --mock-mode`（7/7）、`tsc --noEmit`、`vite build`（1957 modules）、`web/capacitor-ui/tests/*.test.cjs`（123/123）与 `git diff --check` 全通。功能提交 `8e9e06cefe33445fcb1844c84ede34d861efe5ca` 触发 `macos-15` Run `45898259070`（首跑因 runner 拥堵触发 `xcrun simctl launch ETIMEDOUT`，重跑 Job `140184706428` 用时 `17m57s` 全绿）：Node 18.20.4 无 WASM 启动、arm64 Release Archive、未签名 IPA、Hosted Simulator **24/24** 阶段与 Swift 原生沙盒 fixture **49/49** 组全部通过。
- **成品验真与归档**：官方产物归档于 `Local/artifacts/v1.15.4/SillyClient-iOS-v1.15.4-unsigned.ipa`（`194,277,290` 字节，SHA-256 `8aa740a4e38e17af833545dd72668f5b83b217b76ecb79633648c229df6bb8b5`，与 CI `ipa-sha256.txt` 一致）与 `Local/artifacts/v1.15.4/SHA256SUMS.txt`；ZIP `23,725` 条目 CRC、`1.15.4 / Build 55 / com.sillyclient.ios`、`SillyClientCore` 符号、`catalog.json` `displayName`、`ios-loader.mjs` `Intl` 兜底、`src/jimp.js` 纯 JS 降级、Git 桥接 CJS/ESM 包装、5 份前端资产与本地 `dist` 逐字节一致及零 `src/dev` 残留全部核验通过（证据：`Local/evidence/v1.15.4-release/ios-package-audit.json` 与 `Local/evidence/v1.15.4-release/ios-run-45898259070/`）。
- **同步与验收边界**：本记录提交使用 `[skip ci]` 仅推送至 `lts/ios-release-hardening`；尚未合入 `SillyClient_iOS/main` 或在 `SillyClient_Main` 发布 Release，等待用户确认发布范围。`uiInteractionTested: false`、`physicalDeviceTested: false`，物理设备自签表现待真机复测。

## 2026-11-24 iOS v1.15.3 (Build 54) 目录身份自愈与跨端同步验证就绪（待用户敲板发布）

- **问题原因（`#16` / `#15` P0 死锁，及前端 `#11` / `#14` / `#17` / `#20`）**：
  - iOS 重启或重挂载后 APFS 卷设备号 `st_dev` 会发生合法漂移，且自签重装/容器备份恢复会为原目录分配新的 inode 与 birthtime；此前 `IOSInstanceStore` 与 `IOSInstallationLocations` 仅做全字符串精确相等比对，导致已有实例被误判为 `"The registered instance directory was replaced; its contents were preserved"` 而永久死锁（无法启动、管理或删除）。
- **修复内容**：
  - `IOSManagedFiles.swift`：新增 `IOSFileGuard.sameInodeAndBirth(_:_:)`，在要求 `inode:birthSec:birthNano` 完全一致的前提下兼容 APFS `st_dev` 漂移；
  - `IOSInstallationLocations.swift`：新增 `refreshRootIdentity`，对 `direct` 与 `bookmark` 外部授权根容忍仅 `st_dev` 漂移并持久化刷新，保持外部伪造目录拒收；
  - `IOSInstanceStore.swift`：在注册记录与目录内回执 `.sillyclient-installation.json` 引入持久化 `ownershipToken` UUID（覆盖 `prepare`、`migrate`、`recoverRegistration`）；在 `location()` 中新增 `rebindDirectoryIdentityIfOwned`，支持（1）仅 `st_dev` 漂移自愈、（2）`ownershipToken` 一致性恢复自愈、（3）`v1.15.2` 遗留无 token 回执但 `directoryIdentity` 一致且存在 `server.js` + `package.json` 的容器恢复自愈并自动补发 token；对无有效回执的外部目录替换仍严格 fail-closed 拦截。同步修复 `uninstall()` 在 `self.location(id)` 后刷新 `records = try registry()` 及待删状态容忍 `st_dev` 漂移（保持 2 处成功返回满足同步测试契约）；
  - `IOSInstanceRelocation.swift`：`mutationSource` 容忍 `st_dev` 漂移，`relocateStopped` 透传 `ownershipToken`；
  - `IOSNativeTests.swift`：新增第 49 组原生沙盒测试覆盖 `st_dev` 漂移自愈、`v1.15.2` 遗留恢复自愈、`ownershipToken` 复制恢复自愈与外部替换拦截，同步更新 `nativeFixtureGroups` `48 → 49`；
  - 通用前端同步 `provision-timeout.ts`、`native-errors.ts`、`sentry-diagnostic.ts`、`submit-diagnostic-report.ts`、`capacitor-plugin.ts`、`routes/index.tsx` 与单测（严禁同步 `src/dev/`）；版本统一升至 `1.15.3`（Build `54`）。
- **本机与 GitHub Xcode CI 验证**：本机 `node --test tests/ios-*.test.mjs`（120/120）、`verify-ios-cloud.mjs --mock-mode`（7/7）、`tsc --noEmit`、`vite build`（1957 modules）、`web/capacitor-ui/tests/*.test.cjs` 全通。功能提交 `91ef6a6` 触发 Run `45345561913`（arm64 Release Archive 通过，Debug Simulator 因第 49 组测试行 1295 漏 `try` 报错）；补齐 `try` 后提交 `83a0f461672c28029a7479485ce8d5836b3d7378` 触发 `macos-15` Run `45346607797`（18m57s）全绿：arm64 Release Archive、未签名 IPA、Hosted Simulator **24/24** 阶段与 Swift 原生沙盒 fixture **49/49** 组全部通过。
- **成品验真与归档**：官方产物归档于 `Local/artifacts/v1.15.3/SillyClient-iOS-v1.15.3-unsigned.ipa`（`194,316,334` 字节，SHA-256 `3fc6b23e435bdfbc82e320f7c2d1f57587746d1e6a5cbd8c9da3513c23369c5f`，与 CI `ipa-sha256.txt` 及 GitHub Artifact digest 一致）；ZIP `23,723` 条目 CRC、`1.15.3 / Build 54 / com.sillyclient.ios`、`CFBundleDocumentTypes` 与权限描述、SC Bordeaux Revision 3（4/4 资产 SHA-256 `8253f83d…`）及零 `src/dev` 残留全部核验通过（证据：`Local/evidence/v1.15.3-release/ios-package-audit.json` 与 `Local/evidence/v1.15.3-release/ios-run-45346607797/`）。
- **同步与验收边界**：本记录提交使用 `[skip ci]` 仅推送至 `lts/ios-release-hardening`；尚未合入 `SillyClient_iOS/main` 或创建 Release，等待用户敲板发布。`uiInteractionTested: false`、`physicalDeviceTested: false`，物理设备自签表现待实机复测。

## 2026-11-19 iOS v1.15.2 (Build 53) 原生权限适配、选盘退场与默认应用内目录兜底

- **问题原因**：真机录屏（`11-19`）与用户反馈显示，iOS 26/27 液态玻璃下点击系统「文件」选择器右上角「打开」高亮后弹窗常不收起/不回填，且新建向导 `getAppSettings()` 首次启动返回空导致用户被强行卡在系统选盘弹窗；同时自签或无沙盒（如 TrollStore）直读目录在 `startAccessingSecurityScopedResource()` 返回 `false` 或不支持 bookmark 时被拒。
- **修复内容**：
  - `Info.plist`（`native-src/` 与 `ios/App/App/` 字节一致）：保持零受限私有 entitlement（兼容任意自签/侧载证书），补全 `CFBundleDocumentTypes`（声明 `public.folder` / `public.directory` / `public.zip-archive` / `public.json` / `public.plain-text` / `public.image` / `public.data` 就地打开能力）、`NSDocumentsFolderUsageDescription`、`NSPhotoLibraryUsageDescription`、`NSPhotoLibraryAddUsageDescription`、`NSCameraUsageDescription` 与 `ITSAppUsesNonExemptEncryption=false`；
  - `TarvenEnvPlugin.swift`（两份同步）：在 `didPickDocumentsAt` 与 `documentPickerWasCancelled` 补充主线程条件兜底退场 `dismissPickerIfNeeded`、强引用 `retainedPickerController`、开启 `shouldShowFileExtensions`、仅在 `.popover` 下配置 `popoverPresentationController`，并在 `installDir` 成功后保存 `configuredInstancesRoot`；改造 `getAppSettings()` 始终预建 `<App>/Documents/instances` 并默认回落 `configuredInstancesRoot`（同时返回 `defaultInstancesRoot` 与 `documentsRoot`）；
  - `IOSInstallationLocations.swift` & `IOSNativeTests.swift`：对直接可写且通过协调读的目录补充 `"kind": "direct"` 直通读写模式，保留既有 `"bookmark"` 严格校验；
  - 前端（`capacitor-plugin.ts`、`routes/index.tsx`、`NewInstanceWizardModal.tsx`、`RelocateInstanceModal.tsx`、`native-preview.ts`）：iOS 新建实例默认预填应用内共享目录，并在新建向导与迁移存储弹窗「浏览」旁增加 **`应用目录`** 一键切换按钮，同步更新 `tests/ios-ci.test.mjs`、`scripts/run-ios-e2e.mjs` 与 `instance-location-state.test.cjs`；
  - 版本统一升级至 `1.15.2`（Build `53`）。
- **本机与 GitHub Xcode CI 验证**：本机 `node --test tests/ios-*.test.mjs`（119/119）、`verify-ios-cloud.mjs --mock-mode`（7/7）、`tsc --noEmit`、`vite build`（1956 modules）、`web/capacitor-ui/tests/*.test.cjs`（118/118，含 `dev-isolation.test.cjs`）及 `git diff --check` 全通。提交 `d51a5ba8227d6f8289a093b1116ea8d42b05ec90` 触发 GitHub `macos-15` Run `44493020640`（16m11s）全绿：arm64 Release Archive、未签名 IPA、Hosted Simulator 24/24 阶段与 Swift 原生沙盒 fixture 48/48 组全过。
- **成品验真与归档**：官方产物归档于 `Local/artifacts/v1.15.2/SillyClient-iOS-v1.15.2-unsigned.ipa`（194,308,171 字节，SHA-256 `8927bb9349503d3113fade256b47cb9236e45b599a7034e8c9ce5f93a0ec496e`，与 CI `ipa-sha256.txt` 一致）；ZIP 23,723 条目 CRC、`1.15.2 / Build 53 / com.sillyclient.ios`、`CFBundleDocumentTypes` 与权限声明、`SillyClientCore` 符号（`TarvenEnvPlugin` / `dismissPickerIfNeeded`）、3 份打包 JS 哈希及零开发残留均已核验（证据：`Local/evidence/v1.15.2-release/ios-package-audit.json` 与 `Local/evidence/v1.15.2-release/ios-run-44493020640/`）。
- **同步与验收边界**：本记录提交仅更新本文件（`[skip ci]`），随后快进合入 `SillyClient_iOS/main` 并在 `SillyClient_Main` 发布 `v1.15.2`（Windows / Android 本轮跳过）。`uiInteractionTested: false`、`physicalDeviceTested: false`，真机侧载表现待测试设备实测。

## 2026-11-19 iOS 1.15.1 前端同步与正式未签名 IPA 验证交付

- **同步范围**：从 `common-frontend`（`d946b58`）同步统一前端更新（`ManageFolderShell` + `folder-tab-geometry.ts` 一体 SVG 文件夹耳标页签与 `manage-shared-transition.ts` 780ms 刚性同向平切、`HeaderClock`、`CornerResizeCurve` hover/激活态、`interactionLocks`、按需远程轮询、取消/未实现错误收敛、业务源码 `src/dev/` 物理隔离），并一并补齐此前遗漏的 `DeleteConfirmDialog.tsx`、`InstanceMaintenancePanel.tsx` 与 `.overlay-backdrop` 退场虚化收净修正；严格剔除 `src/dev/DevDebugOverlay.tsx` 与 `src/dev/dev-fixtures.tsx`（保持 `src/main.tsx` 无调试浮窗引用）；`src/routes/index.tsx` 三方合并保留首行 `// __SC_TEST__` 标记、`directoryPickerGeneration` 防抖守卫与 `provisionCreatedInstance` 后置 `!isAndroid` 的 `setInstancesRoot` 写入。Swift/ObjC 原生桥与 NodeMobile 未改。
- **版本与本机验证**：`web/capacitor-ui/package.json`、`native-src/Info.plist`、`ios/App/App/Info.plist`、`.github/workflows/build-ipa.yml`、`scripts/run-ios-e2e.mjs` 与 `tests/ios-ci.test.mjs` 统一升至 `1.15.1` / Build `52`（两份 `Info.plist` 字节一致）。本机通过前端 `tsc --noEmit`、Vite 生产构建（1956 modules）、前后两次 `node --test web/capacitor-ui/tests/*.test.cjs`（118/118，含 `dev-isolation.test.cjs`）、iOS Node 回归 `119/119` 与云端 mock `7/7` 套件。
- **GitHub Xcode CI 与成品验真**：功能提交 `9c25453f529e714bb2ccb6df39464a332f84ee68` 触发 `macos-15` Run `44470777902`（16m59s）全绿通过：arm64 Release Archive、未签名 IPA、Hosted Simulator 24/24 阶段与 Swift fixture 48/48 组全部通过。官方产物已归档至 `Local/artifacts/v1.15.1/SillyClient-iOS-v1.15.1-unsigned.ipa`（194,305,748 字节，SHA-256 `976615af47fc7691eb9617bffe3ba0bb87f4e93c74a6b0cc27a82e9eed31158a`）；`ipa-sha256.txt`、ZIP 全部 CRC、`Info.plist`（`1.15.1 / Build 52 / com.sillyclient.ios`）、SC Bordeaux Revision 3（`8253f83d…`）、3 份打包 JS 与本地构建一致性及开发/故障标记零残留全部核验通过（证据：`Local/evidence/v1.15.1-release/ios-package-audit.json` 与 `Local/evidence/v1.15.1-release/ios-run-44470777902/`）。
- **同步与验收边界**：本记录提交仅更新本文件（`[skip ci]`），随后快进合入并推送 `SillyClient_iOS/main`。`uiInteractionTested: false`、`physicalDeviceTested: false`，未声明物理真机或点击式 UI 验收。

## 2026-11-18 iOS 1.15.0 SC Bordeaux 紧急同步（正式 IPA 已通过验证）

- **授权与版本**：按用户紧急指令修复当前 `1.15.0`，提交推送、同步 main、重建并替换现有 Release 安装包；保持 `1.15.0 / Build 51`，不推迟至 `1.15.1`。
- **修复内容**：两份发布资源 `resources/` 与 CocoaPods 实际使用的 `native-src/Resources/` 同步最新 SC Bordeaux，SHA-256 `8253F83DA43971F489A48CDD94F1050A3DD3BABDA0772C1AA5D85300029544F2`；manifest 与原生安装器 companion revision 统一为 `3`，匹配前端既有 revision 3。扩展安装选择 revision 保持为 1，壁纸与用户实例不改。
- **本地验证**：生产前端构建及 TypeScript 检查、前端 106/106、Node 119 PASS / 2 环境可选 SKIP / 0 FAIL、云端 mock 7/7 和 `git diff --check` 通过；新增回归校验两个资源入口的实际主题摘要、前后端 revision 与扩展 revision 边界。证据：`Local/evidence/ios-theme-hotfix-20261118/`。
- **交付流程**：本地门禁后推送 LTS 触发 GitHub macOS Xcode 构建，只有正式 CI 与 IPA 包内主题验真完成后，才将本轮记为已构建；记录提交使用 `[skip ci]` 并快进同步 iOS main，主仓统一替换 `v1.15.0` Release 资产和校验清单。
- **正式构建结果**：功能提交 `07f5488ee27be123de70c0aa6e55d7b2e061ef59` 的 GitHub macOS Run `44164304449` 全绿；arm64 Release Archive、IPA、Hosted Simulator 24/24 阶段与 Swift fixture 48/48 组通过。官方 artifact ZIP 大小、SHA-256 及 CRC 已与 GitHub 元数据核对。
- **新 IPA 与包内证据**：`Local/artifacts/v1.15.0/theme-hotfix-20261118/SillyClient-iOS-v1.15.0-unsigned.ipa`，194,298,059 字节，SHA-256 `8485ef53eea825f82895c4c7814523552471a8a7c69ab0be4b9de90fac6dcb6b`。包内 `1.15.0 / Build 51 / com.sillyclient.ios`、所有 CRC、3 份前端 JS 与本地生产构建一致性及故障注入标记零残留通过；framework 内 4 份主题均为 `8253F83D…029544F2`，3 份 SC Bordeaux manifest 均为 revision 3 且所引用主题/壁纸摘要正确。回执：`Local/evidence/ios-theme-hotfix-20261118/artifact-verification.json`。
- **同步与验收边界**：本记录提交仅改 WORKTREE，使用 `[skip ci]`；随本次交付快进推送 iOS main，主仓统一发布步骤接收已验证 IPA 并替换现有 Release 同名资产。未作真机或点击式 UI 验收，`physicalDeviceTested` / `uiInteractionTested` 均为 false。

## 2026-11-18 iOS 1.15.0 故障演示清理与重新构建

- **清理范围**：删除首页 `DEV_FAULT_TEST_INSTANCE_ID` / `__dev-fault-test-card__`、虚构异常卡片及其持久化、探活、启动和错误展示特殊分支；删除 Logo 长按 620ms 生成 `servicePort` 异常的预览函数、计时 refs、pointer handlers 与提示。普通运行演示、新手引导、Logo 点击切换字体和真实错误诊断 / Sentry 上报保留。
- **平台与版本边界**：保持 `1.15.0 / Build 51`；Swift / ObjC、NodeMobile、两份 `Info.plist` 和其他平台未改。没有独立的仅故障预览测试文件，真实诊断与上报测试继续保留。
- **本地门禁**：`pnpm run build`（含 TypeScript 检查，1951 modules）、前端 106/106、Node 118 PASS / 2 环境可选 SKIP / 0 FAIL、云端 mock 7/7 及 `git diff --check` 通过。证据在 `Local/evidence/ios-no-fault-demo-20261118/`。
- **GitHub 正式构建**：功能提交 `057113dcef0dded654db40ccf1affbcae901297a` 已推送 LTS；`macos-15` Run `44135666970`（16m00s）全绿，完成正式 Capacitor 同步、arm64 Release Archive、未签名 IPA 与 Hosted Simulator 构建验证。模拟器 24/24 阶段、Swift 原生沙盒 fixture 48/48 组全部通过；完整 run JSON、日志、官方 artifact 元数据与测试证据均已归档。
- **新包验真与归档**：`Local/artifacts/v1.15.0/ios-no-fault-demo-20261118/SillyClient-iOS-v1.15.0-unsigned.ipa`，194,244,142 字节，SHA-256 `dfce0f84c730d5f5c13a4c887af6bcda5d20329cd288b09ddef21637032a2083`。官方 IPA / evidence artifact ZIP 摘要、IPA 全部 CRC、包内 `1.15.0 / Build 51 / com.sillyclient.ios` 均已核验；包内三份前端 JS 与本地构建摘要一致，故障卡片和 Logo 注入标记为零。
- **交付顺序与边界**：本地门禁通过后提交并推送 LTS 触发 macOS CI；CI 成功且新 IPA 验证完成后，以 `[skip ci]` 记录提交快进并推送 iOS `main`。不在 iOS 仓库创建 Tag / Release，版本根目录成品及三端总校验清单由主仓统一发布步骤提升。没有真机或点击式 UI 验收，`physicalDeviceTested` / `uiInteractionTested` 均为 false。
- **后续边界**：前端、三端及交接工作流复查只登记为 `1.15.1` 待办，必须等本阶段 `1.15.0` 发布完成后再提上日程，本次未开展该审计。

## 2026-11-17 iOS 1.15.0 前端同步与 GitHub Xcode 自动测试通过

- **同步基线**：将 common frontend `a4308d9`（功能 `8b8982a`、遮罩修正 `d8c7e63`）及此前尚未同步的 `3b78ac0` 接入本工作树，保留 iOS Picker、路径安全、NodeMobile 与平台分支；保留 iOS 专用 onboarding 视口滚动实现，并修正与新路径契约冲突的测试断言。
- **版本面**：前端、CI `APP_VERSION` 与 `Info.plist` 统一为 `1.15.0`；iOS `CFBundleVersion` 从 50 递增到 51，`native-src/Info.plist` 与 `ios/App/App/Info.plist` 字节一致。`pnpm-lock.yaml` 未变，未新增依赖。
- **本机验证**：`pnpm run typecheck`、`pnpm run build`（Vite 1951 modules）、前端测试 106/106、iOS 定向 Node 测试 118/118、全量 `tests/*.test.mjs` 118 PASS / 2 环境可选 SKIP / 0 FAIL、`verify-ios-cloud.mjs --mock-mode` 7/7 套件及 `git diff --check` 均通过。构建仅出现现有静态脚本、字体解析与 chunk 大小提示。
- **GitHub Xcode 构建**：按用户继续执行指令，将功能提交 `ef1a07412bec4b5c091a7fbe9cdead2e028626cb` 推送至 `lts/ios-release-hardening`，触发 `macos-15` Run `44115284251`（attempt 1）。整条作业 19m16s 成功：React 生产构建、iOS Node 回归、真实 Server No-WASM Smoke、arm64 Release Archive、未签名 IPA 和实际 Hosted Simulator 应用构建、测试及证据上传全部通过。
- **自动测试证据**：本次 `simulator-results.json` 为 24/24 阶段，`native-module-results.json` 为 48/48 组 Swift 模块沙盒 fixture；NodeMobile 18.20.4 两轮 HTTP 200、终止后端口关闭，真实 Tavern WebView DOM 及桥接启动/停止/重启、迁移、维护恢复通过。证据在 `Local/evidence/ios-run-44115284251/`，对应源码始终为 `ef1a074`。
- **成品归档（2026-11-18）**：`Local/artifacts/v1.15.0/SillyClient-iOS-v1.15.0-unsigned.ipa` 为 194,244,690 字节，SHA-256 `058f4cc7a1cb2e896ae1a0b7d4859af587d7667572305131a1490f304a689e60`，与 CI 一致；已验证 ZIP magic、全部 CRC 和包内 `Info.plist` 的 `1.15.0 / Build 51`（`com.sillyclient.ios`）。官方 IPA / Simulator artifact ZIP 的大小与 SHA-256 均匹配，模拟器包及完整测试证据已保存，`SHA256SUMS.txt` 仅新增 iOS 条目。
- **交付流程**：本次构建后的提交仅更新本记录，功能源码保持为已通过 CI 的 `ef1a074`；记录提交使用 `[skip ci]`，随后按既有流程将 iOS LTS 快进同步至 `SillyClient_iOS/main`，最终本地及远端 SHA 记录在中央交接文档与本次证据回执中。
- **验证边界**：`uiInteractionTested: false`、`physicalDeviceTested: false`、`visualReviewPerformed: false`、`paidApiTested: false`；未对真机或系统 Files picker 点击交互作通过声明。当前 Windows 主机负责本地预检及 GitHub CI 触发、下载与校验，Xcode 在 GitHub `macos-15` 执行；未创建 Tag / Release。

## 2026-11-15 iOS v1.14.5 (Build 50) 文件选择器代理冲突与非路径输入修复

- **问题原因**（基于 `v1.14.4` Build 49 真机录屏核查）：
  1. 用户在系统「文件」弹窗内进入 `SillyClient > instances` 并点击右上角「打开」后，弹窗收起但「选择或输入路径」仍为空、无错误提示——`v1.14.3`–`v1.14.4` 为捕获下拉手势添加了 `picker.modalPresentationStyle = .formSheet` 与 `picker.presentationController?.delegate = self`，覆盖 UIKit / XPC 选择器内部代理并触发 `presentationControllerDidDismiss(_:)` 提前返回 `PICKER_CANCELLED`；
  2. 用户手动粘贴「文件」面包屑文本 `"我的 iPhone ▸ SillyClient"` 点击「创建」后，直接进入 `LaunchConsoleModal` 在 `10%` 暴露原始英文 `"An absolute local installation path is required"`；
  3. `capacitor.config.json` / `build-ipa.yml` 与 `AppDelegate.swift` 存在重复 `SillyClientCore.TarvenEnvPlugin` 与无效 `registerPluginType:` 注册代码。
- **修复与升版**：
  - `TarvenEnvPlugin.swift` 移除 `UIAdaptivePresentationControllerDelegate` / `presentationController?.delegate` / `.formSheet` 覆盖，改用主队列轻量级 `DispatchSourceTimer`（`>= 0.5s` 分离确认）在未收到结果或取消回调即关闭时返回 `PICKER_DISMISSED_WITHOUT_RESULT` 并补充生命周期 `NSLog`；
  - 清理 `AppDelegate.swift` 与 `packageClassList` 重复插件注册；
  - `install-location.ts` 新增 `validateInstallPathInput` 并接入 `routes/index.tsx` 与 `RelocateInstanceModal.tsx`，`native-errors.ts` 补齐对应中文错误映射；
  - 同步升级至 `1.14.5`（Build `50`），提交 `a0b65e3` 推送至 `origin/lts/ios-release-hardening`。
- **CI 与合干交付**：
  - GitHub Actions `macos-15` Run `43715908309`（attempt 2，耗时 16m33s；attempt 1 因冷启动 `xcrun simctl launch` 300s 超时未进入应用）全绿通过：React 生产构建、Server No-WASM Smoke、48/48 组 Swift 原生 fixture、24/24 阶段 Hosted Simulator E2E（`uiInteractionTested: false`、`physicalDeviceTested: false`）、arm64 Release Archive 与 IPA 打包全部通过；
  - 交付产物 `Local/artifacts/v1.14.5/SillyClient-iOS-v1.14.5-unsigned.ipa`（194,223,855 字节，SHA-256 `4f874d1e83d12249bf51e2a310dcb7e7f5be5ef0b37191fe3e9c6b6b6bb33d62`，与 CI `ipa-sha256.txt` 一致）；
  - 随后快进合入并推送 `SillyClient_iOS/main`，在 `SillyClient_Main` 打 `v1.14.5` Tag 并发布 GitHub Release（继续跳过 Windows 与 Android）；真机 Files / iCloud UI 选择表现待用户侧载本版复测。

## 2026-11-14 iOS v1.14.4 (Build 49) 目录与名称创建分化故障修复

- **问题原因**：`v1.14.3` 上线后出现部分用户可用、iPhone 12 Pro Max（27.2.1）等仍反馈失败的分化情况。逐链核查发现：
  1. `web/capacitor-ui/src/routes/index.tsx` 自 `v1.14.0` 通用前端同步起遗漏了 `normalizeInstanceIdentity`，留空（「新实例」）、中文或带空格实例名传给 `IOSInstanceStore.identity(_:)` 直接抛出 `"An explicit valid instance identity is required"`，仅纯英文 `[A-Za-z0-9_-]` 名称可通过；
  2. `TarvenEnvPlugin.swift` 的 `documentPicker(_:didPickDocumentsAt:)` 先返回 UIKit 再在 `io.async` 异步请求 `startAccessingSecurityScopedResource()`，选择 `Documents/instances` 内部路径因跳过 scope 可通过，而外置「我的 iPhone」/ iCloud 目录可能受远程 picker XPC 回收时序影响丢失临时权限；
  3. `presentPicker` 中 `picker.presentationController?.delegate = self` 先于 `picker.modalPresentationStyle = .formSheet` 设置，且非 `installDir` 操作强行设置了 `picker.directoryURL = self.store.documents`；
  4. `routes/index.tsx` 与 `RelocateInstanceModal.tsx` 部分错误出口与 `native-errors.ts` 缺少身份校验中文翻译。
- **修复与升版**：已修复上述 4 处前端/原生逻辑与回归测试，升版至 `1.14.4`（Build `49`），提交 `b6f1786` 推送至 `origin/lts/ios-release-hardening`。
- **CI 与合干交付**：
  - GitHub Actions `macos-15` Run `43585628585`（耗时 20m55s）全绿通过：React 生产构建、Server No-WASM Smoke、48/48 组 Swift 原生 fixture、24/24 阶段 Hosted Simulator E2E（`uiInteractionTested: false`、`physicalDeviceTested: false`）、arm64 Release Archive 与 IPA 打包全部通过；
  - 交付产物 `Local/artifacts/v1.14.4/SillyClient-iOS-v1.14.4-unsigned.ipa`（194,221,839 字节，SHA-256 `77925def11b4c864818d9d5c1a6abf063997f0ce7db534fef1ed64167c530d18`，与 CI `ipa-sha256.txt` 一致）；
  - 随后快进合入并推送 `SillyClient_iOS/main`，在 `SillyClient_Main` 打 `v1.14.4` Tag 并发布 GitHub Release（继续跳过 Windows 与 Android）；真机（含 27.2.1）Files / iCloud UI 表现待用户侧载本版复测。

## 2026-11-14 iOS v1.14.3 (Build 48) 路径/文件选择失败紧急修复与升版

- **本地记录核对结果**：
  - `Local/docs/CURRENT_STATE.md` 与 `Local/docs/AGENT_HANDOVER.md` 此前仅更新到 Build 46（记录其仍存在选择失败），而本工作树 `WORKTREE.md` 与 `SillyClient_iOS` 主干均已合并至 Build 47（`v1.14.2`）。
  - Build 47 实际只修补了 `IOSInstallationLocations.acquire` 的 `grantRelativePath` 与重映射逻辑，并未解决真实设备上 UIKit 选择器卡死、外部目录授权丢失/陈旧拒用、非安装选择缺少文件协调及前端错误吞咽问题。
- **Build 41–47 仍未解决的根因**：
  1. `TarvenEnvPlugin.swift` 未实现 `UIAdaptivePresentationControllerDelegate` 且未设置 `picker.presentationController?.delegate = self`；`.formSheet` 下滑或点击外部关闭后 `pendingPickerCall` 永不清空，后续所有目录/文件选择全部锁死（`"Another picker is active or the presenter is unavailable"`）；同时缺少 dismiss 过渡等待、孤立回调清理与 `PICKER_CANCELLED` 错误码。
  2. `TarvenEnvPlugin.swift` 的 `dir` / `zip` / `image` / `readText` 回调未经过 `NSFileCoordinator` 协调读取；`dir` 达到 8 个目录上限后永久拒绝新目录；无扩展名图片拼接出末尾带点的文件名；`getAppSettings` 会直接返回已失效的 `configuredInstancesRoot`。
  3. `IOSInstallationLocations.swift` 中 `makeBookmark` 使用 `.minimalBookmark`（改为 `options: []`），`coordinateRead` 未传 `.withoutChanges`，`select` 在脱离协调作用域后才生成 bookmark，`acquire` 遇到 `stale == true` 直接抛错拒绝而不校验目录身份并刷新 bookmark，`requireLocalRuntime` 的局部读写探针未包裹在 `NSFileCoordinator(writingItemAt:options:)` 内。
  4. 前端 `RelocateInstanceModal.tsx` 仍用 `!/cancel/i.test(error.message)` 判断取消；`routes/index.tsx` 的 `handlePickInstallFolder` 缺少 `humanizeNativeError`，`pickInstanceCover` 将非取消报错仅写入 `console.error`；`native-errors.ts` 缺少 iOS bookmark/FileProvider/iCloud/`ENOTSUP` 中文诊断提示。
- **升版与交付范围**：
  - 依据用户指令升级至 `1.14.3`（Build `48`），更新 `native-src/Info.plist`、`ios/App/App/Info.plist`、`web/capacitor-ui/package.json`、`.github/workflows/build-ipa.yml`、`scripts/run-ios-e2e.mjs`、`tests/ios-ci.test.mjs`、`release/v1.14.3.md` 与 `release/CHANGELOG.md`；
  - 仅更新 iOS 并按紧急补丁跳过 Windows 与 Android（后续再整合）。
- **验证与推送**：
  - 提交 `f9b32da` 与 Swift 非可选绑定修复 `4f7c483` 已推送至 `origin/lts/ios-release-hardening`；
  - GitHub Actions `macos-15` Run `43494192516`（耗时 15m35s）全绿通过：React 生产构建、Server No-WASM Smoke、48/48 组 Swift 原生 fixture（含 stale bookmark 身份校验恢复与持久化刷新）、24/24 阶段 Hosted Simulator E2E（`uiInteractionTested: false`）、arm64 Release Archive 与 IPA 打包均通过；
  - 交付产物 `Local/artifacts/v1.14.3/SillyClient-iOS-v1.14.3-unsigned.ipa`（194,221,464 字节，SHA-256 `291fbb0fdaebde4bb4a0306ac0643436c3a25ce0f99fd63d6544c6874cbdc8c5`，与 CI `ipa-sha256.txt` 一致）；
  - 真机 Files / iCloud provider UI 交互需在真机安装本包复测。随后快进合入并推送 `SillyClient_iOS/main`，在 `SillyClient_Main` 打 `v1.14.3` Tag 并发布 GitHub Release（按用户指令仅发 iOS 紧急补丁，跳过 Windows 与 Android）。

---

## 2026-11-13 iOS v1.14.2 Build 47 安装目录授权恢复修复

- **Build 46 的漏测断点**：选择时保存的是 `NSFileCoordinator` accessor 路径，bookmark 却指向 picker URL；恢复时旧代码要求两者路径相等。现有回归用符号链接模拟差异，`resolvingSymlinksInPath()` 把路径合并，漏掉了真实 provider 可能返回不同 accessor URL 的情形。
- **修复**：bookmark 继续作为安全作用域授权来源；恢复时重新协调取得当前 accessor URL，验证原目录 inode 身份，再将授权根下的相对实例路径映射至当前 accessor 根。实例记录持久化授权相对路径并保留原始选择路径别名，避免一次性 accessor 前缀变化后，前端预检与创建仍传旧路径时被误判冲突；不匹配的手动路径仍拒绝。iCloud 仅在明确 `notDownloaded` 时拒绝，已下载目录仍需通过实际本地读写能力探针。
- **回归**：使用互不相关目录覆盖选择、实例目录创建、provider 根路径变化后以同一个原始路径连续重开已有实例、持久化 grant 映射、错误路径拒绝和被替换目录身份拒绝；不再用符号链接模拟 accessor 差异。
- **验证边界**：Actions Run `43440138754` 全绿：48 组原生 fixture、24 项 hosted simulator E2E、arm64 Archive 与 IPA 打包通过。provider accessor 路径变化后重复使用原 exact 路径的回归通过。CI 没有点击真实 Files picker UI，真机 Files provider 仍需设备复测。
- **版本/发布**：保持 `1.14.2`，Build `47`；Release `v1.14.2` 的 iOS IPA 与 SHA-256 附件及文案已替换，IPA SHA-256 为 `545e1ca4e5dcb08714a04da2b34b35ea58e487571e428c4aa7b3b4f3185a4c17`。Windows / Android 未更新。
- **提交/推送/合并**：Build 47 实现与发布记录提交 `8fc20e2` 已推送到 `origin/lts/ios-release-hardening`，并 fast-forward 合入、推送至 `SillyClient_iOS` 的 `main`；随后本条合并记录也同步到两条分支。仅处理 iOS。

---

## 2026-11-13 iOS v1.14.2 Build 46（已由 Build 47 替代）

- Build 46 曾是已发布版本；Build 47 通过 CI 并验证产物后，已替换 Release 中的 iOS IPA 与 SHA-256 校验文件。不修改其他平台。
- Build 46 hosted simulator E2E 通过 Debug harness 注入安装路径，没有真实操作 `UIDocumentPickerViewController`，不能作为 Files 选择链路验收。

---

## 2026-11-13 iOS v1.14.2 Build 45 中间修正（已由 Build 46 替代）

- **Build 44 仍未解决的点**：其 bookmark 创建/解析使用 raw security-scope flags；iOS 官方目录授权流程应使用 `.minimalBookmark` 创建、默认 options 解析。此前 Foundation closures 均被测试替身覆盖，未验证真实 Foundation bookmark 往返。
- **修正**：恢复 iOS bookmark 官方调用；新增 Foundation bookmark 创建、重建解析、所选外置目录读写和 scope 释放测试。选择与 bookmark 恢复失败会记录阶段、scope 返回值及 NSError domain/code；前端不再把含 `cancelled` 的 provider 错误当成用户取消静默吞掉，只忽略显式 `PICKER_CANCELLED`。
- **版本**：保持 `1.14.2`，Build 升至 `45`。此修改不宣称已通过真实 iPhone Files/iCloud provider；需先通过 CI，再由用户在目标 iPhone 上复测。

---

## 2026-11-13 iOS v1.14.2 Build 44 外部 Files 选择回调修复（待 CI 与真机验证）

- **症状根因**：文件夹选择回调曾在 `locations.select` 内立即执行 `NSFileCoordinator` 写协调和创建/移动/读取能力探针；部分 iCloud/第三方 Files provider 会拒绝这些操作，导致系统已选中但前端没有回填。
- **修复**：选择阶段只完成目录身份、沙盒边界、安全作用域 bookmark 保存和路径返回；外部目录能力探针延迟到真正创建实例时。安装目录 resolve/reject 统一回主线程，避免 Capacitor 回调跨队列丢失。
- **授权**：Xcode 16.4 将 typed security-scope bookmark 成员标为 iOS unavailable，改用 Foundation raw flags（creation `1 << 11`、resolution `1 << 10`），且创建 bookmark 只传 security-scope flag。
- **版本**：营销版本保持 `1.14.2`，Build 升至 `44`。本节不代表真机 Files/iCloud 已验收；必须等待 CI 构建并在真实 iPhone 上复测。

---

## 2026-11-13 iOS v1.14.2 Build 43 文件夹确认与外部目录授权修复（待 CI 构建）

- **根因**：Build 41 只恢复了空路径拦截；原生 `UIDocumentPickerViewController` 的文件夹初始化没有显式传 `asCopy: false`，Files 中可以进入文件夹但不能将当前文件夹作为授权目录确认。
- **修复**：`native-src/TarvenEnvPlugin.swift` 与 Xcode 镜像改为 `forOpeningContentTypes: [.folder], asCopy: false`，保留 security-scoped bookmark、路径回填和创建链路；静态 CI 断言同步收紧。
- **补强**：外部 Files 目录的 bookmark 创建与解析均显式使用 `.withSecurityScope`，避免首次选择后创建/重启时无法重新取得目录授权。
- **版本**：营销版本保持 `1.14.2`，Build `43` 用于区分前一轮仍未解决的 Build 42。
- **边界**：只改 iOS 原生选择器和对应测试/版本元数据，不改后端、Android、Windows 或 Main。

---

## 2026-11-13 iOS v1.14.2 Build 41 安装目录回归修复（待 CI 构建）

- **根因**：前端同步后丢失了本地创建的安装目录必选拦截；iOS 向导在路径为空时会把创建请求静默交给 Documents 默认落点，导致用户认为目录选择没有生效。
- **修复**：恢复本地实例空路径阻断，提示必须点击「浏览」选择安装目录；保留已完成的 iOS picker、`root/exact`、路径回填与实例子目录链路。新增静态回归断言。
- **版本**：保持营销版本 `1.14.2`，iOS Build 升至 `41`，用于区别已发布但包含回归的 Build 40。
- **验证**：前端 `72/72 PASS`、iOS Node `118 PASS / 0 FAIL`、`verify-ios-cloud --mock-mode` `7/7` 通过；待 macOS CI 重新构建后再确认新 IPA。

---

## 2026-11-11 iOS 1.14.2 (Build 40) 安装目录修复与官方发版（已构建与发布）

- **版本变更**：前端与 iOS 两份 `Info.plist` 已从 `1.14.1 / Build 39` 升至 `1.14.2 / Build 40`；两份 plist SHA-256 保持一致。
- **功能修复**：新建实例向导补齐 iOS 身份透传，目录选择保留 `root/exact` 模式，Documents 实例根预填与所选路径回填、创建、持久化和启动链路保持一致；新增路径与 AST 回归覆盖。
- **验证结果**：`pnpm run typecheck`、`pnpm run build`、前端测试 `72/72 PASS`、iOS Node 测试 `118 PASS / 0 FAIL`、`verify-ios-cloud.mjs --mock-mode` 的 `7/7` 套件及 `git diff --check` 已通过。
- **平台边界与构建**：Windows 无 Xcode，正式未签名 IPA 由 GitHub Actions macOS-15 官方构建（Run `42871644356`，17m28s 全量通过）交付；产物 `SillyClient-iOS-v1.14.2-unsigned.ipa`（194,197,945 字节，SHA-256 `e7c6fbae6b167762c684c148da726b0815771e8f6ec4550d05cd3cbf46ea847c`）。
- **发版记录**：已完成发版文案 `release/v1.14.2.md` 与更新日志 `release/CHANGELOG.md` 编制，已正式发布 GitHub Release `v1.14.2` 并推送远端 Tag。

---

## 2026-11-11 iOS 新建实例安装目录排查（前端漏传已修，真机症状待确认）

- **用户反馈范围**：新建实例的安装目录无法选择；尚未确认是浏览无响应、系统选择器无法确认文件夹，还是确认后不回填，不能把以下前端修复视为真机问题已解决。
- **确定修复**：首页向 `NewInstanceWizardModal` 补传 `isIOS={isIOS}`，恢复 iOS 文件夹确认说明，并隐藏不支持的运行时 ZIP 安装入口。创建链路保留原生选择器的 `root/exact` 模式，确保 Documents 实例根预填和原生选定目录按父目录处理；用户手动编辑路径切换为精确路径。新增 AST 与路径模式回归；修复前 AST 接线测试失败，修复后通过。
- **浏览器验证**：本地前端 `http://127.0.0.1:3024/?nativePreview=1&platform=ios&wizard=local`，390x844 触屏视口、模拟 iOS 桥接下，浏览按钮发送 `pickDirectory({ purpose: "installation" })`；含空格路径完整回填，取消保留已有路径且不显示错误；创建请求使用所选父目录下的实例子目录，持久化路径一致，点击进入后启动请求保持同一路径。全程仅操作合成实例，不读取或操作用户实例；截图和日志在 `Local/临时/ios-install-picker-20261111/`。
- **验证边界**：最终前端类型检查、构建、72/72 前端测试、路径及 AST 子集测试、Node 测试（118 PASS / 2 SKIP / 0 FAIL）、`verify-ios-cloud.mjs --mock-mode` 和 `git diff --check` 通过。浏览器测试与 Windows 主机模拟不等同于 iPhone 系统选择器、权限持久化或完整 CI 验收；未在真机重现用户症状。
- **平台边界**：仅修改 iOS 前端、对应回归与本记录。`native-src/`、`ios/App/App/`、Swift/ObjC、NodeMobile 与其他仓库未改；版本保持 `1.14.1` / Build `39`，未生成或替换 IPA，未提交、推送或发布。

---

## 2026-11-10 iOS 1.14.1 (Build 39) 同步统一前端交互式聚焦引导与零撕裂遮罩基准（已构建与验证）

- **同步基线**：同步最新统一前端基准（`3b78ac0` / `7c20f7a` 及 Android `bfe5b0e` 零撕裂引导基线），版本保持 `1.14.1` / Build `39`。
- **引导重构与交互闭环**：
  - 彻底清理已下线的 23 张废弃教程截屏及 `LegacyMigrationModal` 历史死代码。
  - 落地全新交互式聚光灯引导体系（`OnboardingSession`、`OnboardingGuide`、`onboarding-runtime`、`onboarding-viewport` 与 `useOnboardingTarget`），采用视口自适应 SVG Mask 切割，根除大阴影造成的 GPU 瓦片饥饿与高刷屏撕裂。
  - 补齐沙箱环境生命周期与消息代理（`lib/onboarding-mode.ts`），`index.html` 注入沙箱 CSP 隔离与隔离 Storage 模拟。
  - 管理面板完成竖屏布局优化（`ToggleSwitch`、字号梯级、`is-stacked` 项目排列与软键盘弹起联动避让）。
- **平台契约守护**：
  - 严格保持 `routes/index.tsx` 第一行测试契约标记 `// __SC_TEST__ iOS 平台契约守卫与自动化测试标记`。
  - 严格守护 iOS 专属终端文案与提示符：`iOS 控制台`、`ios >`、`iOS 进程内环境（可查看服务运行日志）` 及 `SillyClient ${APP_VERSION} · iOS · NodeMobile`。
  - 管理面板局域网描述严格保持跨平台移动端文案：`移动宿主默认建议关闭，只在明确需要局域网访问时开启`。
  - 新建向导保持 iOS 目录选择引导文案与禁止从 ZIP 安装运行时约束；`lib/install-location.ts` 保持 `normalizeInstanceIdentity` 导出。
  - 原生镜像代码 `TarvenEnvPlugin.swift`、`TarvenEnvPlugin.m`、`TavernViewController.swift`、`Info.plist` 与 `ios/App/App/` 保持 100% SHA-256 双向一致。
- **全量测试与验证**：
  - 前端类型检查与构建通过：`pnpm run typecheck` 0 错误，`pnpm run build` 成功。
  - 前端单测套件：`node --test web/capacitor-ui/tests/*.test.cjs` 71 项全部 PASS。
  - iOS 运行时与云端探针：`node --test tests/ios-runtime.test.mjs` 32 项 PASS，`node scripts/verify-ios-cloud.mjs --mock-mode` 7 大套件全部 PASS。
  - iOS 工作树全量测试：`node --test tests/*.test.mjs` 120 项全量通过（118 PASS / 2 SKIP / 0 FAIL）。
- **产物更新**：
  - 重新打包未签名 IPA 归档：`Local/artifacts/v1.14.1/SillyClient-iOS-v1.14.1-unsigned.ipa`（192,372,331 字节，SHA-256 `137e05b9057a131b37c250e0079235d5c8e000b80bc377c9ff63ab688f4c5854`）。
  - 同步更新 `Local/artifacts/v1.14.1/SHA256SUMS.txt` 校验清单。

---

## 2026-11-08 iOS 1.14.1 (Build 39) 同步 common 前端交互锁（已提交推送并合入 main）

- **同步基线**：追加同步 common `cc692f5`（记录 `8c15cc9`），版本保持 `1.14.1` / Build `39`；iOS 提交 `f698315` 已推送 `lts/ios-release-hardening` 并快进合入 `main`。
- **交互闭环**：新增统一 `isBackgroundInteractionBlocked` 与透明 `LayerBackdrop`，覆盖浮层打开/退场、删除维护、启动/创建进度和下拉刷新；浮层期间阻断背景点击、拖动和下拉刷新，内联重命名输入仍可用。
- **平台边界**：未修改 `native-src/`、`ios/App/App/`、Swift/ObjC、NodeMobile、Android、Windows 或 Main；iOS 终端仍保持 `iOS 控制台` / `ios >`。
- **验证事实**：`pnpm run typecheck`、`pnpm run build`、`git diff --check`、`node --test web/capacitor-ui/tests/*.test.cjs`（39/39）、`node --test tests/*.test.mjs`（118 pass / 2 skip / 0 fail）和 `node scripts/verify-ios-cloud.mjs --mock-mode`（7 套件全绿）均通过。构建仅有既有静态脚本、字体与 chunk 大小警告。
- **产物边界**：未重新打包 IPA；继续沿用既有 `Local/artifacts/v1.14.1/SillyClient-iOS-v1.14.1-unsigned.ipa`（Build 39，SHA-256 `db116a3046ad79fdcb8c4fd3f570ff338d067009ec661bc0bc320402d977c979`）。

---

## 2026-11-08 iOS 1.14.1 (Build 39) 通用前端同步（已提交推送并合入 main）

- **同步基线**：从 `lts/common-frontend` 的功能提交 `7f44d2e`、记录提交 `0c1bc90`，再追加 `cc692f5` / `8c15cc9`，同步 ZIP 数据迁移收敛、v4 引导图、实例卡片和浮层交互锁；通用前端版本保持 `1.14.1`（版本提交 `e12b9f2`）。
- **功能闭环**：创建向导不再提供旧实例迁移/原地接管/JSON 备份；已创建实例通过「实例管理 → 存储路径」完成 ZIP 只读预检、可选配置与密钥导入、ZIP 导出。`archivePath` 与 `archiveUri` 双通道、原生取消返回值和 iOS runtime ZIP 限制均有前端测试覆盖。
- **iOS 平台边界**：未修改 `native-src/`、`ios/App/App/`、NodeMobile、Swift/ObjC 或任何后端契约。终端链路由 `routes/index.tsx`、`InstanceCarousel`、`InstanceCard`、`RunningConsoleCard` 逐层传递 `isIOS`，保持 `iOS 控制台`、`ios >`、`iOS 进程内环境（可查看服务运行日志）`，不向 iOS 显示 Android shell 文案。
- **代码清理**：移除 `LegacyMigrationModal`、旧 JSON 实例备份 API 与两张废弃引导图；保留 `InstanceRelocationResult` / `LegacyInstanceLocation` 类型兼容现有 iOS 存储状态模块，未恢复已删除的旧迁移入口。
- **当前验证**：`pnpm run typecheck`、`pnpm run build`、`git diff --check` 已通过；前端测试 **39/39 PASS**，iOS Node 测试 **118 pass / 2 skip / 0 fail**，`verify-ios-cloud.mjs --mock-mode` 7 套件全绿。CI、推送和新 IPA 尚未执行，不能把本轮表述为已发布。
- **现有产物基线**：`Local/artifacts/v1.14.1/SillyClient-iOS-v1.14.1-unsigned.ipa`，194,903,882 字节，SHA-256 `db116a3046ad79fdcb8c4fd3f570ff338d067009ec661bc0bc320402d977c979`，Build 39。该文件为既有产物，本轮未重新打包。

---

## 1. 职责与范围边界 (Scope & Boundaries)

- **所属仓库**: `SillyClient_iOS`
- **标识分支**: `lts/ios-release-hardening`
- **授权修改范围**:
  - `native-src/` 与 `ios/App/App/`：Swift 原生宿主、Capacitor 插件桥接、NodeMobile 进程监管、Documents 沙盒管理；
  - `web/capacitor-ui/`：iOS 适配前端与纯净界面布局；
  - `scripts/`：云真机探针、模拟器自动化、E2E 测试脚本；
  - iOS 编译、IPA 构建与发布打包流程。
- **严禁事项 (Forbidden Boundaries)**:
  - 严禁在 Xcode 工程与 `native-src` 之间制造代码分叉，任何原生改动必须严格双向同步；
  - 严禁引入不安全的非沙盒私有 API 或引入未授权付费模型接口；
  - 严禁擅改已冻结的原地接管（Takeover）防误删和 Keychain 凭据安全契约。

---

## 2. 核心架构契约 (Invariants & Constraints)

1. **单嵌入式 NodeMobile 进程模型**：遵循 `IOS-RUNTIME.md`，多实例共享一个宿主生命周期，单 Worker 执行；
2. **Documents 安全沙盒契约**：所有实例物理路径严格约束在合法作用域内，支持 Security-Scoped Bookmark 持久化授权；
3. **原生与 Xcode 工程 100% 镜像一致性**：`native-src` 与 `ios/App/App` 保持完全同步；
4. **全套自动化测试网全绿**：正式交付必须以最新记录中的 Node、前端、云端与构建门禁为准；本轮前端同步后的单测为 39/39 PASS，尚不等同于完整 CI 或真机验收。

---

## 3. 本树推进与改动记录 (Worktree Activity Log)

| 日期 | 操作人 / 提交 | 改动摘要与内部验证结果 | 状态 |
| :--- | :--- | :--- | :---: |
| 2026-11-08 | Agent（iOS `f698315`，common `cc692f5`） | 同步浮层背景交互锁：覆盖浮层/退场/删除维护/启动创建进度，透明屏障阻断背景点击拖动，下拉刷新仅在无浮层时启用；typecheck、build、39项前端测试、118 pass/2 skip Node测试与 verify-ios-cloud 全绿。已推送 LTS 并快进合入 main。 | 已交付 |
| 2026-10-09 | Agent (4ae7b82) | 预设扩展多镜像源加速与重试机制、config.yaml 默认开启服务端插件、全面清洗 Xcode 镜像分叉与测试后门、拔除悬空占位符 | 已提交 |
| 2026-10-11 | Agent | 严格遵循 LTS 规约设立独立工作树 `release-hardening-ios`，分支对齐至 `lts/ios-release-hardening`，完成依赖 Junction 挂载与全量测试验证 | 长期加固 |
| 2026-10-11 | Agent | 跨端通用前端 1.12.0 基准对齐（竖版 687×843 锁定缩放、连体沟槽轨、向导溶变遮罩、密码状态作废）、版本号升级至 1.12.0（Build 30）、41 项前端单测 + 116 项运行时测试 + verify-ios-cloud 7 大套件 100% 全绿 | 已提交 |
| 2026-10-12 | Agent | 跨端通用前端 1.12.1 基准同步（3张透明镂空封面资产引入、管理菜单卡片取消毛边遮罩改由容器 overflow 裁圆角、引入动态透明度感知 ManageInstanceCard 与背景色衬底）、版本号升级至 1.12.1（Build 31）、41 项前端单测 + 116 项运行时测试 + verify-ios-cloud 7 大套件 100% 全绿 | 待合流发布 |
| 2026-10-12 | Agent | 同步双端 1.13.0 契约：①安装源=创建意图铁律（createIntent 全链路：前端卡片剥离一次性安装源 + doLaunch 闸门 + 原生 prepare 拒静默重装顶替）；②迁移向导逐项容错（onFailure 不阻断）与标记语义修正（空结果写标记/异常与稍后再试不写）；③向导预填已登记存储根 + 安装目录必选拦截 + 创建成功登记存储根；④打通导出实例 ZIP 链路（存储路径页签新增导出行 + 原生运行态守卫）；⑤无默认路径契约对齐 Windows（getAppSettings 精简、AppSettingsDrawer 去默认档）；⑥拔除死代码：migrateLegacyInstances 四端全移除、3 份零引用 ios-loader.js 拷贝、IOSDebugHarness 白名单同步；版本升级 1.13.0（Build 32）、42 项前端单测 + 116 项运行时测试 + verify-ios-cloud 7 大套件 100% 全绿 | 待推送 |
| 2026-10-13 | Agent | 同步主仓通用前端新基线 `f0be259`（差量 667b83a..f0be259）：coverTone.ts 底板体系（白天 #fbfafc/黑夜墨色渐变/动态紫酒红中段）、InstanceCard/Carousel/StoppedCard 的 isDynamic 透传、ManageInstanceModal 大重构（ManageTabTrack、ManageItem isPortrait 化、motion-slot 保存键、封面底板接入）上回贴 iOS 增量（onPasswordMutationStart、isWindows 路径显示、导入/导出行、移动宿主文案）并恢复 Main 存储迁移行（修复 iOS 上搬迁入口不可达的断链）、switchThemeMode 双参 is-shedding 逻辑、黑夜玻璃底对齐 #1a1625/80、向导创建按钮验收色号；Build 33；42 前端单测 + 118 运行时测试 + verify-ios-cloud 7 套件全绿 | 待推送 |
| 2026-10-16 | Agent | 同步主仓通用前端 `55edc3b` 基线（差量 4f72f1b..04e695d，v1.13.0 发布版）：flat-capsule 按钮体系全端归一（16 个文件：8 个逐字节一致直拷 + CornerResizeCurve 新组件 + AppSettingsDrawer/ManageInstanceModal git-apply 直贴 + 9 个含平台逻辑文件手工移植）、遮罩关闭同步淡出（POPOVER_EXIT_MS 300）、删除进度条（DeleteConfirmDialog 新结构 + Web 演示 1.4s 模拟延迟）、设置行悬停（setting-row/label）、时钟胶囊 group 悬停；保留 iOS 全部平台接线（IME isComposing 守卫、InstanceAccessScope、迁移容错、存储三入口）；前端调色板静态断言同步更新；Build 34；42 前端单测 + 118 运行时测试 + verify-ios-cloud 7 套件全绿 | 已推送 |
| 2026-10-17 | Agent | 同步通用前端 `3f1c112`（差量 `55edc3b..3f1c112`）：新手引导 12 张当前界面图、顶栏小图按高度适配；终端去掉缩放柄并删除 `CornerResizeCurve`，顶栏与日志同一深色；动态壁纸拨杆收成 `52×32` / 拨杆 `24×24`，开态保留绿色自发光，缓存键 `toggle-glow1`。iOS 引导保留设置密码与存储权限步骤，迁移文案不写默认路径。Build 35 | 已推送（CI Run `38938203177` 模拟器 E2E 探针超时失败，构建本身 BUILD SUCCEEDED，属已知 VM 抖动） |
| 2026-10-17 | Agent | 同步通用前端 `bd45fb2`（差量 `3f1c112..bd45fb2`）：缩放手柄归位——新增重写版 `CornerResizeCurve`（`OUTSET 12`、静息 48°/热态 78°、四层弧线），终端回到 `ios-task-surface` 毛玻璃壳 + 内嵌日志井并挂回手柄，管理菜单改为外层全屏居中壳 + 内层设计帧 `zoom` 缩放并挂手柄，`styles.css` 补 `animate-manage-panel` 弹跳动画，`routes/index.tsx` 给终端补 `LayerBackdrop`。仅改前端，原生/Swift 未动；iOS 终端文案仍走 `iOS 控制台` / `ios >` / `iOS 进程内环境` 分支，无 Android shell 字样。版本 1.13.1（Build 36）。前端 build、42 项前端单测、118 通过 / 2 跳过运行时测试、verify-ios-cloud 7 套件全绿 | 已推送 `05fa50b`，CI Run `38976627615` 18m30s 全绿 |
| 2026-10-17 | Agent | 修终端提示符平台串台（`4d5e4e4`）：`terminalDisplayPrompt` 原先只在未选中实例时区分平台，选中 iOS 实例后会落回安卓那套 `~ $`；现统一走 `isWindows ? 路径提示符 : (isIOS ? "ios >" : "~ $")`。`tests/ios-runtime.test.mjs` 加静态断言守住。仅前端，原生未动；build、42 项前端单测、118 通过 / 2 跳过运行时测试、verify-ios-cloud 7 套件全绿 | 已推送，CI Run `38978480577` 出最终 1.13.1（Build 36）IPA |
| 2026-11-02 | Agent | 修复 iOS 用户反馈“只能浏览文件夹无法选择文件夹”缺陷（原生 `UIDocumentPickerViewController` 明确指定 `[.folder]` UTType、预建 Documents/instances 根、前端配置 `pathMode: "root"` 明确引导）；全面升级 CI/CD 流水线适配 macOS 15 与 Xcode 16.4 CoreSimulator（编译 `@rpath/libswiftWebKit.dylib` 消除 iOS 18 缺失符号崩溃、Ruby 动态修复 App 目标至 iOS 15、消除 `simctl launch` 120s 阻塞挂起）；已推送至远端 `lts/ios-release-hardening`（commit `6b91884`）；GitHub Actions Run `41339411594` 9m10s 100% 全绿（全部 18 步骤通过、22 阶段 E2E、45 组原生测试通过）；产出正规免签 IPA（SHA-256: `5d356a74242b41909a79f4aaccf045daf5ca1b0ec7aada3a1d2981532aa82729`，大小 194,041,253 字节），完整证据归档于 `Local/evidence/ios-run-41339411594`，正式 IPA 归档于 `Local/artifacts/v1.13.1/` | 已推送并100%绿通过 |
| 2026-11-02 | Agent | 同步变色龙沉浸式取色策略与点击光效自选设置：①前端控制台对齐 Android 交互（支持沉浸式取色开关、全时/单次取色模式切换与点击光效联动，取色关闭时禁用并联动关闭光效）；②原生端扩展 TarvenEnvPlugin（getRenderEngineSettings / setRenderEngineSettings）及 UserDefaults 持久化；③TavernViewController 实现低占用取色控制与单次取色防抖（单次取色首帧后 500ms 校准并停止探针，常态完全 0 采样；轻触光效联动 TopScrimBarView.sweepGloss）；④前端与原生三端对齐契约通过 verify-ios-cloud 7 大套件、46 项前端单测 + 118 项运行时测试 100% 全绿 | 已推送 |
| 2026-11-04 | Agent (3c4fb81) | 同步通用前端 v1.14.0 新基线（commit ff3ec42）：①彻底拔除 WhatsNewModal 弹窗及其全局逻辑；②引入 SegmentedSwitch、TerminalWell、frozenCoverPlate 冻结盖板体系；③升级 MapleMono Variable 字体与新版封面资产；④完美保留 iOS 平台独有接线与沙盒契约（保持 iOS 控制台/ios > 提示符、文件夹选择沙盒引导、实例密码作废时序与移动宿主局域网说明）；⑤版本升级至 1.14.0（Build 38）；46 项前端单测 + 118 项运行时测试 + verify-ios-cloud 7 套件 100% 全绿；产出免签 IPA（SHA-256: `56acd43f4c51b21a826f4ecc2ceb905db3d501c08a1bba92624a081dc67e2dca`，大小 194,799,830 字节）归档于 `Local/artifacts/v1.14.0/` | 已推送 |
| 2026-11-07 | Agent | 同步通用前端新手教程图集全面重构（v4 25张卡片式教程）与实例就地内联重命名（InstanceRenameField / InstanceCardDrawer / console-card 体系）：①彻底替换淘汰的旧引导图集，接入新版 25 张 v4 引导图；②实例卡片重构引入抽屉展开与就地重命名体系，保留 iOS 双击编辑与密码锁安全契约；③保留 iOS 平台独有接线与沙盒契约（保持 iOS 控制台/ios > 提示符、文件夹选择沙盒引导、移动宿主局域网说明）；④46 项前端单测 + 118 项运行时测试 + verify-ios-cloud 7 套件 100% 全绿；产出免签 IPA（SHA-256: `db116a3046ad79fdcb8c4fd3f570ff338d067009ec661bc0bc320402d977c979`，大小 194,903,882 字节）归档于 `Local/artifacts/v1.14.0/` | 已推送 |
| 2026-11-07 | Agent | 升版至 1.14.1（Build 39）：①对齐通用前端 1.14.1 基线；②原生 Info.plist（native-src 与 ios/App/App 逐字节镜像一致）版本号对齐 1.14.1，Build 号递增至 39；③前端单测 46/46、运行时测试 118 pass (2 skip)、verify-ios-cloud 7 大套件 100% 全绿；产出免签 IPA（SHA-256: `86682692683f807bebe38199d2bb8fde72d1a10617b3b9b953fbe25270921231`，大小 194,903,863 字节）归档于 `Local/artifacts/v1.14.1/` | 待推送 |

---

## 4. 交付与推送门禁 (Milestone & Delivery Gate)

- **本地门禁**:
  1. `node scripts/verify-ios-cloud.mjs --mock-mode` 7 大套件 100% PASS；
  2. `node --test tests/*.test.mjs` 117 项全量通过（115 pass, 2 optional skip, 0 fail）；
  3. `node --test web/capacitor-ui/tests/*.test.cjs` 41 项单测 100% PASS。
- **中央登记协议**:
  - 本树过程记录就地沉淀在上方第 3 节；
  - **当且仅当向远端分支执行 `git push` 或产出正式 IPA 时**，才向 `Local/docs/CURRENT_STATE.md` 与 `.worktrees/README.md` 登记事实索引。
