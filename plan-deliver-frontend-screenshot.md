# Plan: /deliver — frontend 變更自動附系統截圖

Approved 2026-12-08.

## Constraints & Success Criteria
- 成功：GitLab repo 的 frontend 變更，`/deliver` 開出的 MR description 內嵌一張
  這個分支實際畫面的截圖。
- 觸發：repo 有 `package.json` 的 `dev` script，且 diff 含 UI 檔
  (`*.vue` `*.tsx` `*.jsx` `*.css` `*.scss` `*.html`)。
- 截圖絕不擋交付：拿不到就照開 MR，body 不註明缺圖。
- `--no-screenshot` 可跳過；`--no-mr` 時整步不跑。
- 只改 `skills/deliver/SKILL.md` 與測試，不新增全域規則。

## Chosen Direction
- **Chosen Approach:** Step 4.7（push 之後、Step 5 之前）由 agent 自動截圖。
  - 環境：本地 dev server。已在跑就沿用，沒跑就背景啟動，截完只關自己起的。
  - 頁面：agent 從 diff 推斷（component → router → URL）。
  - 工具：Claude Code 用 claude-in-chrome (`save_to_disk`)；沒連線或在
    Codex/agy 上退回 headless Chrome CLI。
  - GitLab：`POST /projects/:id/uploads`，回傳的 markdown 放進 body。
  - GitHub：不嵌圖（沒有上傳 PR 圖片的 REST API），最後回報本地路徑。
- **Alternatives considered:**
  - 使用者提供截圖 — 最可靠，但不是全自動。
  - GitHub 把圖 commit 進分支 — 圖檔永久進 git history。
  - 只用已在跑的 dev server — 得記得先開。
  - 只用 headless — 需登入的頁面一律拿不到。

## How It Fails
- 拿不到截圖（沒瀏覽器、dev server 起不來、要登入）→ 照開 MR；body 不註明，
  但 `/deliver` 的最後回報說明原因。
- dev server 殘留 → 只 kill 自己啟動的 PID；啟動等待上限 60 秒。
- 推斷錯頁面 → 上傳前先看圖確認含變更的畫面，無法確認就當拿不到。
- 敏感資料 → 只截本地 dev server，不碰 staging / production。
- uploads API 失敗 → 照開 MR，回報本地路徑。
- **Test Plan:** `tests/deliver-forge-detect.test.sh` 斷言 Step 4.7 在 Step 5
  之前、GitHub 段落不呼叫 uploads、`--no-screenshot` 有記載、失敗不中止 Step 5。
- `[unverified]`：實際截圖與上傳尚未在真的 GitLab frontend repo 觀察到。
