# Plan: review-judge — plan 實作後的獨立審查與裁判

Approved 2026-12-31. Origin: reviewing nxl-shipping-server MR !997 in a separate
session, then handing the review to a fresh judge subagent, overturned two of the
reviewer's proposed fixes (a Redis lock released before commit; a savepoint that
cannot survive a deadlock). The author's own session would have carried its
rationale into both roles — this skill keeps the reviewer and the judge out of it.

## Constraints & Success Criteria
- **觸發時機**：`/plan` Step 9 實作完成後、`/precommit` 之前自動執行；`/next-ticket`
  每張 ticket 做完也執行。只寫在指示裡，不加 hook（同樣的錯發生兩次再升級成
  receipt + stop-guard）。
- **兩個獨立 subagent，依序執行，context 互相隔離**：
  - 審查：diff、plan 的 Constraints 與 How It Fails（ticket 模式加 Acceptance
    Criteria）、`reviewer-rules`。不拿 Chosen Direction 的推理，也不拿主 agent 的說明。
  - 裁判：同一份 diff 與規格，加上審查的**結論**（不含推理）。逐條判
    成立／部分成立／不成立／無法判斷，附 `file:line`，並補上漏掉的問題。
- **模型**：審查與裁判都用主 agent 的下一階：Fable→`opus`、Opus→`sonnet`、
  Sonnet→`haiku`；Haiku 沒有下一階，說明無法執行。
- **結果處理**：主 agent 逐字並列審查意見與判決，自己的意見另外分段標示；
  成立照修、部分成立照裁判修正後的版本修、不成立列出但不修、無法判斷問使用者；
  主 agent 不同意某條判決時寫出理由讓使用者決定；修完不再跑第二輪審查。
- **只支援 Claude Code**：Codex/agy 上說明不支援，不退化成主 agent 自己審。
  Codex/agy 的 subagent 能力 `[unverified]`。
- **review-gate 保留**，當所有 commit 的保底。
- **成功標準**：第一次在真實的 plan 上跑完後檢查：裁判有沒有推翻審查的錯誤、
  使用者有沒有收到逐字的判決、成本大約多少。在那之前 CLAUDE.md 標為 `[unverified]`。

## Chosen Direction
- **選定做法**：新增 `skills/review-judge/SKILL.md`（兩份 subagent 說明範本與處理
  規則），在 `commands/plan.md` Step 9 和 `commands/next-ticket.md` 加入呼叫步驟，
  新增 `tests/review-judge.test.sh`，更新 CLAUDE.md 清單、ARCHITECTURE.md §5 與
  §The Enforced Loop。
- **考慮過的其他做法**：
  - 掛在 `/deliver` 開 MR 前強制執行並讓 review-gate 退役：沒有 plan 可以當規格
    對照，時間點較晚。
  - 只做成手動 skill：不會自動跑。
  - receipt + stop-guard：強制力最高，但要判斷 session 是否從 `/plan` 開始，太複雜；
    hook 也證明不了判決被誠實處理。
  - 主 agent 審、subagent 只當裁判：審查本身就帶著作者的立場。

## How It Fails
1. subagent 失敗、逾時或模型不可用 → 停下來告訴使用者，不自己審，也不默默繼續。
2. 改動還沒 commit → diff 用 merge-base 到工作目錄，包含未追蹤的新檔。
3. ticket 模式下分不出單張 ticket 的 diff → 給整條分支的 diff，標出 ticket 的
   `Scope` 檔案作為審查重點。
4. plan 缺少規格段落 → 用現有的內容，寫明缺了哪一段。
5. 主 agent 過濾判決 → 只靠逐字並列的規定約束（已接受的風險）。
6. 主 agent 是 Haiku → 說明無法執行。
- **測試計畫**（`tests/review-judge.test.sh`）：模型對應表；審查範本不含 Chosen
  Direction／Alternatives，裁判範本不含審查推理；失敗時不得自己審；diff 含未追蹤
  檔案；`plan.md` Step 9 與 `next-ticket.md` 在 `/precommit` 之前呼叫；Codex/agy
  不支援的說明。`skills-install.test.sh` 自動涵蓋新 skill。
- **實際驗證**：第一個真實 plan 跑完後依成功標準確認，再拿掉 `[unverified]`。
