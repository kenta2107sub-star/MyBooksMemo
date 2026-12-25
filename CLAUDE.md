# CLAUDE.md（MyBooksMemo）

Claude Code 用の指示。Mac とクラウドの両方で使う。
このリポジトリは公開なので、個人情報と秘密の値をどのファイルにも書かない。

## 最初に読むもの

1. `progress.md` の「現在のフェーズ」、「直近の決定事項」の末尾、「次のアクション」
2. `AGENTS.md` の「プロジェクト標準コマンド」「Code Conventions」「絶対ルール」「承認が必要な操作」「既存リポジトリでのコミット前規則」。Codex と共通の決まりなので、下の読み替えを当てて守る
3. 仕様に関わる変更では、`design/` の該当する設計書

`AGENTS.md` は Codex 用に書かれている。Claude Code では次のように読み替える。

| AGENTS.md の記述 | Claude Code での扱い |
|---|---|
| モデルの指定、`.codex/agents/` への委譲、`/start`、Codex Security | 使わない。実装・文書・確認は自分で行う |
| `debug-runner` などのスキル名 | 一覧にあれば使う。なければ、その決まりの目的（原因の証拠をそろえる、実現できるかを先に試す）を自分で満たす |
| 「Codex Cloud taskの強制ゲート」と `.codex/cloud-*.md` | 適用しない。下の「クラウドでの作業」に従う |
| `.codex/hooks.json` によるコミット前の検査 | 動かない。`progress.md` の更新と README の要否を自分で確かめる |
| `codex/*` ブランチ | `claude/*` など、`main` 以外の作業用ブランチならよい |

README の更新が要るかは、`.codex/flow.md` の「README の最新化ルール」にある更新トリガー表だけを読んで決め、判断と理由を `progress.md` に書く。

## 進め方

- 設計書、README、`progress.md` は、対応するコードと同じコミットに含める
- `workers/` を変えたら、`workers/` で `npm run typecheck`、`npm test`、`npx wrangler deploy --dry-run` を通す。`npm run deploy --dry-run` は `--dry-run` が渡らず、本物のデプロイになる
- 開始時に `.claude/hooks/session-start.sh` が `workers/` の依存を確かめる。何も表示されなければ、`package-lock.json` と合っている
- クラウドと Mac の作業は、片方を `main` へマージしてから、もう片方を始める。どちらも `progress.md` を変えるので、並行すると競合する
- バグは、ログや再現テストで原因を確かめてから直す。3回直しても直らなければ、止まって相談する
- 文書とコードが食い違うときはコードに従い、見つけた食い違いを最後の返答で挙げる
- 確認したことと、推測・未確認を分けて報告する。静的に読んだだけのものは「未確認」と書く

## 承認

push と PR の作成は、依頼に書かれていなければ、作業の始めに一度だけまとめて聞く。
次の操作は、そのつど先に承認を取る。

- PR のマージ、`main` への push
- Workers のデプロイ、公開中の Workers や Gemini API への通信
- ファイルやブランチの削除
- 依頼にない仕様・見た目・費用・権限の変更

## Macでの作業

コマンドの詳しい形は、本人の `~/.claude/CLAUDE.md` に従う。

- 作業用ブランチを作る前に、GitHub の `main` を `own-git.sh` で取り込む。クラウドで先に進んでいることがある
- `workers/` の依存が違うと表示されたら、`npm ci` で入れ直してから検査する。npm の通信には `allowed_domains` に `registry.npmjs.org` を付ける
- `wrangler` は、`WRANGLER_LOG_PATH` を `$TMPDIR` の下にして動かす。付けないと、ログを書けずに EPERM が出る
- iOS のコードを変えたら、`ios-build.sh test MyBooksMemo` で確かめる。`AGENTS.md` の `xcodebuild` の手順の代わりに使う。対象はリポジトリ本体のフォルダに固定なので、iOS の作業は worktree ではなく本体で行う
- `.claude/settings.json` と `.claude/hooks/` は、サンドボックスの中の git から書き換えられない。フックはサンドボックスの外で動くので、この保護を保つため、フックから呼ぶスクリプトは `.claude/hooks/` に置く。これらが変わる取り込みやブランチの切り替えが失敗したら、打つコマンドを本人に渡す

## クラウドでの作業

Linux の VM で動く（`CLAUDE_CODE_REMOTE` が `true`）。Xcode はない。

- `workers/` の依存が違えば、開始時の処理が `npm ci` で入れる。失敗したらログの場所が表示される
- iOS のコードは、PR で動く CI（`.github/workflows/ios-tests.yml`）の結果で確かめる。`workers/` や文書だけの PR では動かない。「The job was not acquired by Runner」はランナー不足で、コードの失敗ではない
- `gh pr` と `gh issue` は使えない。GitHub の操作は `gh api repos/{owner}/{repo}/...` で行う
- push していない変更は、VM が回収されると消える。push の承認があれば、区切りごとに push する

次の作業は Mac が要る。何を、どのコミットで、何のために行うかを書いて、本人に渡す。

- 実機とシミュレータでの確認
- Workers の実際のデプロイと、`GEMINI_API_KEY`・`WORKERS_SHARED_SECRET`・`CLOUDFLARE_WORKERS_URL` の登録。これらの値はクラウドの環境にも入れない

## 返信

日本語で、結論から書く。質問には、まず「はい」か「いいえ」で答える。
専門用語は初めて使うときに短く説明する。
