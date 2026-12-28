# book000/dotfiles

このリポジトリは、chezmoi を使用して dotfiles と AI エージェント設定を管理するものです。

chezmoi 管理から削除・rename した旧ファイルは `home/.chezmoiremove` に旧 target path を記録し、次回の `chezmoi apply` / `chezmoi update` で自動削除します。Claude Code / Codex の session・cache・plugin などの runtime state は対象外です。

Linux では chezmoi 管理下の user-level systemd timer が `update.sh --force` を日次実行し、停止中に予定時刻を逃すと user manager の次回起動時に補完します。service は AI CLI 起動時の更新と共通の `flock` を使うため、同時実行は直列化されます。AI CLI 起動時の更新は24時間に1回へ制限され、反映後に `~/.config/mise/config.toml` の宣言に対して `mise install` を実行します。TTY がない更新では、ローカル変更された managed file を `~/.cache/chezmoi-update/drift-backups/` に権限 `0700` の日時付きディレクトリで退避してから反映します。退避は自動削除されません。

## インストール方法

### 推奨: 3 ステップインストール（より安全）

```bash
# ステップ 1: スクリプトをダウンロード
curl -fsSL https://raw.githubusercontent.com/book000/dotfiles/master/install.sh -o /tmp/install.sh

# ステップ 2: スクリプトを確認（推奨）
less /tmp/install.sh

# ステップ 3: 実行
bash /tmp/install.sh
```

### ワンライナー（自己責任）

```bash
curl -fsSL https://raw.githubusercontent.com/book000/dotfiles/master/install.sh | bash
```

### 非対話モード

CI や自動化で使用する場合は、`NO_INTERACTIVE=1` を設定してください:

```bash
NO_INTERACTIVE=1 bash /tmp/install.sh
```

非対話モードでは、以下の設定がスキップまたはデフォルト値で作成されます:

- `.gitconfig.local`: `.gitconfig.local.example` からコピー（後で手動編集が必要）
- `.env`: `chezmoi apply` 前に `.env.example` から自動コピー（作成後に手動編集が必要）
- mkwork の `work_root`: デフォルトで `~/work` に設定

## インストール後の設定

インストール完了後、以下のファイルを編集してください:

### 1. .gitconfig.local

Git のユーザー名とメールアドレスを設定します:

```bash
vim ~/.gitconfig.local
```

### 2. .env

Discord Webhook URL などの環境変数を設定します:

```bash
vim ~/.env
```

### 3. PATH の設定

`~/.local/bin` が PATH に含まれていない場合は、シェル設定ファイル（`~/.bashrc`）に以下を追加してください:

```bash
export PATH="$HOME/.local/bin:$PATH"
```

### 4. Chrome MCP Router

Chrome MCP Router を使う場合は、最初にローカル release を作成します。MCP 設定が `--project` を使う場合は、同じ project を指定して bootstrap してください。これにより smoke test も router の project 設定から browser URL を解決します。

```bash
CHROME_MCP_PROJECT=<project> ~/bin/update-ai-agents.sh --only chrome-mcp-router
```

project を使わず browser URL を直接指定する構成では `CHROME_MCP_BROWSER_URL` を使用します。どちらも未指定の場合は `http://127.0.0.1:9222` を使用します。

```bash
CHROME_MCP_BROWSER_URL=http://127.0.0.1:9222 ~/bin/update-ai-agents.sh --only chrome-mcp-router
```

ホスト固有の MCP 設定では `npx` ではなく `/home/<user>/bin/chrome-mcp-router.sh` のような絶対 path を command に指定してください。launcher は `~/.local/share/chrome-mcp-router/current` の検証済み release だけを実行し、24 時間以上更新されていなければ別プロセスで更新を開始します。`--project` が指定されている場合、更新の smoke test も同じ project を `~/.config/chrome-mcp-router/config.json` から解決します。更新は staging で `initialize` を確認後に `current` を atomic に切り替えるため、実行中の MCP は再起動しません。

## サポート環境

- **OS**: Ubuntu, Debian
- **アーキテクチャ**: x86_64 (amd64), aarch64/arm64

macOS と Windows は現在サポートされていません。

## ツールバージョン管理

`mise`（https://mise.jdx.dev/）を使用して、`gh`・`ghq`・`roots`・`gitleaks`・`maven`・`ripgrep`・`yq`・`arbitre`・`hadolint`・`shfmt`・`devcontainer-cli`・`delta`・`lazydocker`・`oxker` などの CLI ツールおよび言語ランタイムのバージョンを管理しています。バージョンの宣言は `home/dot_config/mise/config.toml` で行います。CLI ツールは再現性のため exact version に固定し、Renovate が更新 PR を作成します。言語ランタイムは `node = "24"` のように意図したバージョン系列を宣言します。

`mise.lock` は現時点では使用しません。CLI は config 自体で exact version に固定してバージョン再現性を確保し、Renovate の更新 PR で CI の CLI smoke test を通してから更新します。将来、download URL や checksum まで固定する必要が生じた場合は lockfile の導入を別途検討します。

非対話の Bash と Codex の shell tool では、管理対象の `~/.bash_env` を通じて `mise env` を読み込みます。これにより、TUI を使わない `codex exec` でもカレントディレクトリに対応した `mise` のツールと環境変数を利用できます。

## セキュリティに関する注意事項

`curl | bash` 方式には以下のリスクがあります:

- **部分的なコンテンツ実行**: TCP 接続が途中で切れた場合、不完全なスクリプトが実行される可能性があります
- **サーバー側のコンテンツ切り替え**: User-Agent を検出して、異なるコンテンツを配信される可能性があります

より安全にインストールするには、3 ステップインストール（ダウンロード、確認、実行）を推奨します。

## コミット時のシークレットスキャン

`git commit` 実行時に、ステージ済み差分内のシークレット(API キー、トークンなど)を [gitleaks](https://github.com/gitleaks/gitleaks) で検知し、検知した場合はコミットをブロックします。`git config --global core.hooksPath` を `~/.config/git/hooks` に設定することで、dotfiles を導入した全 Git リポジトリで有効になります。
gitleaks は `home/dot_config/mise/config.toml` で検証済みバージョンに固定し、Renovate の mise manager で更新します。更新 PR では既知形式のダミーシークレットを実バイナリで検知できることを統合テストで確認します。

**既知の制約:**

- リポジトリ側で `core.hooksPath` がローカル設定として上書きされている場合、このグローバルフックは効きません(Git の標準仕様)。
- `gitleaks` コマンドが見つからない場合は fail-open(警告を表示した上でコミットを続行)します。`install.sh` が mise 経由で `gitleaks` を自動インストールしますが、`--skip-gitleaks` でスキップした環境や、dotfiles 導入前の環境ではスキャンが行われません。
- 誤検知が発生した場合は、対象リポジトリに独自の `.gitleaks.toml` を配置するか、`git commit --no-verify` でバイパスしてください。

## Trilium アップロード

既存ノートの更新には、そのノート自身の `triliumUploadTool` ラベルが必要です。新規作成後にラベルの付与が失敗した場合、再実行しても自動復旧しません。ノートの所有者と内容を確認したうえで手動で復旧してください。

## Claude Code 通知機能

Claude Code がユーザー操作を必要とする場合に、Discord Webhook を使用して通知する機能が実装されています。

### 通知されるイベント

1. **セッション完了通知 (Stop hook)**
   - Claude が処理を完了した際に通知
   - 最新 5 件の会話履歴を含む

2. **権限リクエスト通知 (PermissionRequest hook)**
   - Claude がツールの使用許可を求めている際に通知
   - リクエストされたツール名と入力パラメータを含む

3. **ユーザー操作必要通知 (Notification hook)**
   - 以下のタイプの通知が Discord に送信されます:
     - `permission_prompt`: 権限プロンプトが表示された場合
     - `idle_prompt`: Claude がアイドル状態の場合

### 通知抑制機能

ユーザーがターミナルを監視し即座に対応している場合、Discord 通知は不要です。そのため、以下の仕組みで通知を抑制します:

- **60 秒の待機時間**: 通知イベントが発生してから 60 秒待機してから通知を送信
- **新規プロンプトによるキャンセル**: 待機中にユーザーが新しいプロンプトを送信した場合、通知をキャンセル
- **UserPromptSubmit hook**: プロンプト送信を検出し、待機中の通知をキャンセル

この機能により、ユーザーが Claude Code を監視しながら対話している場合は通知が送信されず、不要な通知を削減できます。

### 設定方法

通知機能を有効にするには、`~/.env` ファイルに以下の環境変数を設定してください:

```bash
# Discord Webhook URL (必須)
DISCORD_CLAUDE_WEBHOOK=https://discord.com/api/webhooks/...

# メンション先のユーザー ID (オプション)
DISCORD_CLAUDE_MENTION_USER_ID=123456789012345678
```

## Codex CLI の設定、グローバルガイダンス、skill

`~/.codex/config.toml` にはプロジェクトの信頼状態や hook の承認ハッシュなど、Codex が更新するマシン固有の状態が保存されます。`chezmoi apply` は [modify_ テンプレート](https://www.chezmoi.io/user-guide/manage-different-types-of-file/#manage-part-but-not-all-of-a-file)で dotfiles 管理対象のキーだけを反映するため、これらの実行時状態は上書きされません。新規環境では初回の適用時に設定ファイルを作成します。

`chezmoi apply` により `home/dot_codex/AGENTS.md` は `~/.codex/AGENTS.md` に展開されます。Codex CLI はこのファイルだけで、Git・PR・検証・chezmoi の共通方針を参照できます。Claude Code の設定ファイルを前提にはしません。このファイルは英語で記述されます。成果物の言語は対象リポジトリの規約に従います(このリポジトリの規約はルートの `AGENTS.md`)。

Codex CLI では custom slash command の代わりに user scope の skill を使います。次の skill は `~/.agents/skills/` に展開され、`$` を付けて明示的に実行します。

- `$issue-pr <issue-number-or-url> [...]`: GitHub Issue から PR 作成と PR 後フロー開始までを進めます。複数 Issue は `$issue-pr 336 337` のように指定し、すべてが一意かつ open で対象 repository に属すること、Issue ごとの scope・acceptance criteria・review evidence・closing keyword を確認します。すべての Issue の aggregate 最終ゲートが通るまで 1 件の PR を作成しません。
- `$issue-pr-all [--label <name>]... [--exclude <number>]... [--limit <N>]`: 対象 repository の open Issue(PR を除く)をまとめて 1 件の PR にします。引数なしでは全 open Issue(上限 20 件)が対象で、`--label` は AND 条件、`--exclude` は Issue 番号の除外、`--limit` は件数の上限です。常に `$issue-pr-deep` に委譲し、解釈不能・実装不能・矛盾する Issue があれば `request_user_input` で確認します。
- `$ticket-pr <ticket-key-or-url>`: Jira チケットから PR 作成と PR 後フロー開始までを進めます。
- `$glitchtip-pr [issue-id-or-url]`: GlitchTip issue から PR 作成と、user が明示的に要求した verified Resolve までを進めます。
- `$pr-health-monitor <pr-number-or-url>`: CI、競合、PR 本文、Codex/Copilot レビューを確認し、XDG state に close/merge、CI failure、conflict、Copilot review を記録します。external scheduler がない `start` は `foreground_required` を返します。持続した terminal を user が明示的に用意できる場合だけ `watch` を foreground で実行します。GlitchTip callback は state に保存しません。
- tmux 内で実行中の Codex では、PR monitor が専用 tmux window を起動し、live watcher lock と同じ PID の state を bounded interval で確認できた時だけ active とします。確認できない場合は新しい window を停止して `foreground_required` と watcher PID の clear を記録し、canonical PR URL を含む `$resume-pr-monitor <PR URL>` の fallback を報告します。active な watcher の後に initial CI/review observation が失敗した場合は、watcher を inactive とせず別の observation failure として報告します。dispatcher は pending event を固定形式の `$resume-pr-monitor` prompt として登録済み pane へ配送できます。dispatcher は prompt 入力後に短く待って Enter を送り、同じ event を再注入しない at-most-once delivery を使います。`UserPromptSubmit` hook が一致する prompt を確認した場合だけ delivery を submitted と記録します。Codex が ready と記録された直後に user が入力を始めると text が混在し得るため、この mode はその race を許容する場合だけ使用します。tmux 外または pane registration が失敗した場合は、monitor を開始せず manual resume fallback を報告します。
- `$resume-pr-monitor <pr-number-or-url>`: restart、agent capacity 不足、tmux 非対応、watcher 停止後に fresh GitHub state から event を reconcile し、lease を取得した pending action だけを処理します。watcher は action を実行しません。ChatGPT Desktop/Web の Scheduled Tasks を利用できる場合は project context の resume を予定できますが、local shell の detached watcher として扱いません。
- `$handle-pr-reviews <pr-number-or-url>`: 未解決の PR レビュースレッドを処理します。
- `$i-have-adhd`: ADHD の読み手向けに、行動優先・番号付き手順・進捗明示の出力へ切り替えます。`stop adhd mode` または `normal mode` で解除します。
- `$deep-review <pr-number-or-url>`: 複数観点で変更をレビューします。
- `$lite-review <pr-number-or-url>`: 重点観点を短時間でレビューします。
- `$issue-pr-deep <issue-number-or-url>` / `$issue-pr-lite <issue-number-or-url>`: 規模に応じて Issue から PR を作成します。実環境でしか確認できない変更は deep に回し、対象リポジトリの `Verification Environment` 節に従って検証します。PR 本文の `Verification: pending` の間は draft のままにし、ready にしません。
- `$glitchtip-pr-deep <issue-id>` / `$glitchtip-pr-lite <issue-id>`: 規模に応じて GlitchTip issue から PR を作成します。
- `$pr-cleanup <pr-number-or-url>`: マージ済み PR の後処理を行います。
- `$wait-for-copilot-review <pr-number-or-url>` / `$wait-for-pr-close <pr-number-or-url>`: PR の状態を durable event として監視します。PR watcher は detached 起動を行わず、persistent terminal の foreground `watch` または resume fallback を使います。watcher は GlitchTip callback descriptor を受け付けず、保存・実行もしません。merge 後の GlitchTip Resolve は `$resume-pr-monitor` の後に user が明示的に開始する verified GlitchTip flow でのみ行います。
- `$check-container-status [directory]`: Docker Compose プロジェクトの状態を確認します。
- `$code-clarity`: コードの設計の明快さ(責務の所有者、導出できる状態、失敗の分類、API の小ささ、テストの観点)を確認し、不要な概念を削るための指針を参照します。
- `$agents-md-maintainer`: `AGENTS.md` のエージェント向けガイダンスを保守します。
- `$rtk`: RTK の利用手順を参照します。
- `$trilium`: Trilium 連携の手順を実行します。

skill を更新しても Codex CLI の一覧に反映されない場合は、Codex を再起動してください。

## Claude Code コマンド

### i-have-adhd

`/i-have-adhd` を実行すると、行動優先・番号付き手順・進捗明示の出力へ切り替えます。`stop adhd mode` または `normal mode` で解除します。スキルは `home/dot_claude/skills/i-have-adhd/SKILL.md` として管理されます。

### code-clarity

設計の明快さを保つための skill です。新しいフィールド、状態、エラー型、分岐、型、設定を足す変更や、読みにくくなったコードの整理で参照され、`coding-common.md` の Design Clarity 節と `issue-pr-deep` / `issue-pr-lite` から呼ばれます。スキルは `home/dot_claude/skills/code-clarity/SKILL.md` として管理され、Codex 向けは `home/dot_agents/skills/code-clarity/` に置かれます(`references/` は両方で同一に保ち、`tests/unit/test_code_clarity_skill.sh` が検証します)。

### test-audit

`/test-audit [path]` で、プロジェクト(または指定パス配下)のテストコードをすべて見直します。専用ブランチのワークツリー上で、価値の低いテストの削除と統合、弱いテストの修正、不足するテストの追加を行い、別のサブエージェントによる検証とテスト実行を経てから、PR を作成するかを確認します。スキルは `home/dot_claude/skills/test-audit/SKILL.md`、判断基準は同じディレクトリの `references/criteria.md` で管理されます。

### issue-pr

GitHub の issue を確認し、対応のためのブランチを作成して PR を作成する Claude Code コマンドです。

```
/issue-pr <issue_number>
```

**注意**: Plan Mode（`/plan`）が有効な状態では実行できません。`issue-pr` skill 側で Plan Mode を検知すると即座に停止するため、実行前に Plan Mode を終了してください。

このコマンドは以下の流れで動作します：

1. **Worktree の作成**: `EnterWorktree` でこの Issue 専用の作業ツリーを作成
2. **Issue 内容の取得**: `gh issue view --repo` で Issue のタイトル・本文・コメントを取得します。番号のみを指定した場合は `origin`、`origin` の親リポジトリ、`upstream` を探し、フォークでは upstream の Issue 番号も指定できます。複数のリポジトリに同じ番号の Issue があるときは `AskUserQuestion` で選択し、どこにも見つからないときは探したリポジトリを列挙して停止します。URL を指定した場合はその URL のリポジトリを使います
3. **spec（設計）の作成**: Fact/Decision separation に基づく自前の Spec 作成により要件を対話的に確認し、spec を作成
4. **spec のレビュー**: `spec-reviewer` sub-agent を明示的にディスパッチしてレビューを実施
5. **spec の Issue コメント投稿**: レビュー後の spec を GitHub Issue にコメントとして投稿
6. **spec の承認**: `AskUserQuestion` でユーザーに承認を求める
7. **plan（実装計画）の作成**: Task 契約に基づく自前の Plan 作成により plan を作成
8. **plan のレビュー・Issue コメント投稿**: `plan-reviewer` sub-agent を明示的にディスパッチしてレビューした後、記録として Issue にコメントを投稿する(承認ゲートはない)
9. **ブランチ作成・実装**: Conventional Branch 名でブランチを作成し、plan を実行
10. **検証・ローカルコードレビュー**: 動作確認と `/deep-review` を実施
11. **PR 作成**: PR を作成し、CI 確認・Copilot レビュー対応まで行う

`issue-pr-deep` は plan の前に設計の確認(`code-clarity` 基準)を行い、`issue-pr-deep` / `issue-pr-lite` はどちらも実装後に不要な追加を削る削除パスを実施します。

OS 固有の API や権限、外部サービスの実レスポンス、実行アカウントや実機構成に依存する変更、または前提が推測の変更は、spec の段階で「実環境の検証が必要」と判定して `issue-pr-deep` で扱います。検証環境は対象リポジトリの `AGENTS.md`(なければ `CLAUDE.md`)の `Verification Environment` 節から読み、宣言がなければ質問して停止します。PR 本文には `Verification: <pending|done|waived|not-required>` の 1 行を書き、`pending` の間は draft で作成して `/pr-health-monitor` も ready にしません。検証できない事象は、理由と本番での観測方法を書いて `waived` にできます。

**使用例:**

```bash
# Issue #49 に対応
/issue-pr 49

# Worktree 作成 → spec 作成・レビュー・承認 → plan 作成・レビュー → ブランチ作成 → 実装 → PR 作成 → CI 確認 → Copilot レビュー対応
```

### issue-pr-all

対象リポジトリの open Issue(PR を除く)をまとめて 1 件の PR として設計・実装・作成する Claude Code スキルです。明示的に実行したときだけ起動します。

```
/issue-pr-all [--label <name>]... [--exclude <number>]... [--limit <N>]
```

- 引数なしの既定は全 open Issue で、上限は 20 件です。`--limit` で変更できます。
- `--label` は複数指定すると AND 条件(すべてのラベルを持つ Issue)、`--exclude` は指定した Issue 番号を対象から外します。
- 上限を超える Issue は Issue 番号の昇順で先頭から上限件数だけを対象にし、残りは PR 本文の「対象外 Issue」に記載します。
- 規模判定は行わず、常に `issue-pr-deep` に複数 Issue として委譲します。spec・plan は Issue ごとにコメントされ、PR 本文には実装した Issue だけを `Closes #<number>` で 1 行ずつ列挙します。
- 解釈不能・実装不能・他の Issue と矛盾する Issue があれば、`AskUserQuestion` で除外・指示して続行・全体停止をユーザーに確認します。
- 0 件の場合は PR を作成せず停止します。PR のマージはユーザーの明示指示があるまで行いません。

### ticket-pr

Jira チケットを確認し、対応のためのブランチを作成して PR を作成する Claude Code スキルです。
`issue-pr` の Jira チケット版です。Jira MCP を使用してチケット情報を取得します。

```
/ticket-pr <ticket_key_or_url>
```

引数には Jira チケットキー（例: `PROJECT-123`）または URL（例: `https://company.atlassian.net/browse/PROJECT-123`）を指定します。

#### Jira 課題タイプとブランチタイプの対応

| Jira 課題タイプ | ブランチタイプ |
|---|---|
| Epic / Story / Task / New Feature / Improvement | `feat` |
| Bug | `fix` |
| Documentation | `docs` |
| Refactoring / Technical Debt | `refactor` |
| Sub-task | 親チケットに準拠、不明なら `feat` |

#### プランモードで実行した場合

プランモード（`/plan` コマンドで起動）で実行すると、以下の作業を行います：

1. **Jira チケット情報の取得**: Jira MCP でチケット内容を取得
2. **ユーザーへの質問** (不明点がある場合のみ): 不明点や仕様の確認を対話的に質問
3. **外部仕様の確認**: 必要に応じて外部依存や最新仕様を確認
4. **要件定義書の作成**: 詳細な要件定義書を作成
5. **Jira チケットへのコメント投稿**: 要件定義書を Jira チケットにコメントとして投稿
6. **プランファイルへの記載**: 実装計画をプランファイルに記載
7. **ExitPlanMode の実行**: プランモードを終了し、ユーザーの承認を待つ

#### 実行モードで実行した場合

1. Jira チケット情報を MCP で取得
2. チケットタイプからブランチタイプを決定しブランチを作成
3. 実装を行い PR を作成（PR に Jira への言及は含めない）
4. Jira チケットに PR URL を含む完了コメントを投稿
5. `/pr-health-monitor` でポスト PR フローを実行

**使用例:**

```bash
# チケットキーで指定
/ticket-pr PROJECT-123

# URL で指定
/ticket-pr https://company.atlassian.net/browse/PROJECT-123
```

### glitchtip-pr

GlitchTip の issue を調査し、対応のためのブランチを作成して PR を作成し、user が明示的に要求した場合に検証済みの GlitchTip Resolve を行うスキルです。
`issue-pr` の GlitchTip 版ですが、GlitchTip issue は GitHub リポジトリとの紐付け情報を持たないため、実行中のカレントリポジトリを対象とする点が異なります(`ticket-pr` と同様の前提)。

```
/glitchtip-pr [issue-id-or-url]
```

引数には GlitchTip issue ID(例: `4821`)または issue の URL を指定します。省略した場合は、未解決 issue の一覧から対話的に選択します。

このコマンドは以下の流れで動作します:

1. **GlitchTip issue の特定・取得**: 引数があれば ID/URL から直接取得、なければ組織を解決して未解決 issue 一覧から選択
2. **Worktree の作成**: `EnterWorktree` でこの issue 専用の作業ツリーを作成
3. **規模判定**: 例外メッセージ・スタックトレースから規模を判定し、`glitchtip-pr-deep`(spec 承認 + plan レビューのフルフロー)または `glitchtip-pr-lite`(直接実装)に処理を委譲
4. **実装・PR 作成**: `glitchtip-pr-deep` の場合は `issue-pr` と同様の流れ(spec/plan は Trilium にアップロード)で実装し、`glitchtip-pr-lite` の場合は spec/plan を作らず直接実装したうえで、PR を作成
5. **PR マージ後の verified Resolve**: user が明示的に要求した場合だけ、PR がマージされたこと、issue permalink、PR body を再確認して GlitchTip issue を Resolved にする(マージされずクローズされた場合は変更しない)

**使用例:**

```bash
# issue ID で指定
/glitchtip-pr 4821

# 未解決 issue 一覧から選択
/glitchtip-pr
```

## `/deep-review` スキル

外部プラグインに依存しない自前のコードレビュースキル。
`home/dot_claude/skills/deep-review/SKILL.md` として管理され、`chezmoi apply` で `~/.claude/skills/deep-review/SKILL.md` にデプロイされる。

### 使い方

```bash
# PR をレビューする
/deep-review 123
/deep-review https://github.com/owner/repo/pull/123

# ローカル diff をレビューする（引数なし）
/deep-review

# 自動修正モード（自分の PR またはローカル diff のみ）
/deep-review --fix

```

### 特徴

- **外部依存なし**: `code-review@claude-plugins-official` や `pr-review-toolkit@claude-plugins-official` を一切使用しない
- **独自パイプライン**: 独立したサブエージェントを並列起動して観点別に候補を出し、別のサブエージェントが各候補を検証する。検証結果は マージ前必須 / 後続対応 / 未検証 / 対象外 の 4 分類で ledger に記録する（確信度は内部用で、スコアによる除外はしない）
- **PR/ローカル diff 両対応**: 引数ありで PR モード、引数なしでローカル diff モード
- **既定は review モード**: コミット・push・PR 本文更新・作業ツリー変更を行わず、フックもブロックしない。書き込みは ledger と PR モードの開発者向けコメントのみ
- **`--fix` モード（自分の PR またはローカル diff のみ）**: 検証済みの マージ前必須 指摘だけを自動修正する。PR モードではコミット → push を行い、ローカル diff モードでは作業ツリーのみ編集してコミットしない
- **開発者向け PR コメント**: スキルディレクトリ内 `scripts/` の `render-comment.sh` で生成し、`validate-comment.sh` で検証してから投稿する（`ledger.sh` が指摘の状態を管理する）
- **偽陽性抑制**: 各エージェントに「無視すべきもの」を明示して精度を確保

### レビュー観点

固定レビュアー 6 件は `home/dot_claude/skills/deep-review/reviewers/*.md` に 1 ファイル 1 観点で定義されており、`chezmoi apply` で `~/.claude/skills/deep-review/reviewers/*.md` にデプロイされる。

#### ZIP でのインポート

`home/dot_claude/skills/deep-review/` ディレクトリは、補助スクリプト（`scripts/`）、検証用リファレンス（`references/regression-cases.md`）、レビュアー定義（`reviewers/`）をすべて内包しており、このディレクトリだけを ZIP 化して Claude にインポートしても動作する。`SKILL.md` は `${CLAUDE_SKILL_DIR}` 基準でファイルを参照し、スクリプトは実行ビットに依存しないよう `bash "$SKILL_DIR/scripts/<name>.sh"` で呼び出す（`scripts/` 配下は `executable_` プレフィックスを付けず、リポジトリ上と展開後でファイル名が一致するようにしている）。

Codex 向け（`home/dot_agents/skills/deep-review/`）にも同じスクリプトと `references/regression-cases.md` が置かれているため、変更時は両方を同期させる（`tests/unit/test_deep_review_layout.sh` が内容一致を検証する）。

| 観点 | 内容 | 定義ファイル |
|---|---|---|
| CLAUDE.md 準拠 | CLAUDE.md / rules の指示との整合性 | `reviewers/a-claude-md-compliance.md` |
| バグ・正確性 | 変更差分中心の大きなバグの検出 | `reviewers/b-bugs-correctness.md` |
| 履歴コンテキスト | blame・log を踏まえた問題、同ファイルへの過去 PR の指摘との照合（PR モードのみ）| `reviewers/c-history-context.md` |
| コード内コメント整合 | docstring・コメントの指示との整合 | `reviewers/e-code-comment-quality.md` |
| セキュリティ | 入力検証・認可・シークレット漏洩・AI-PR 固有リスク | `reviewers/f-security.md` |
| パフォーマンス・サイレント障害・型設計/テスト | 不要ループ・N+1・ホットパスへの影響、エラー握り潰し・不適切なフォールバック、不変条件の表現・重要パスのテスト欠如 | `reviewers/g-performance-errors-types.md` |

### プロジェクト固有レビュアーの追加

`deep-review` を使う各リポジトリは、固定 6 観点に加えて自リポジトリ独自のレビュー観点を追加できる。レビュー対象リポジトリのルート（`git rev-parse --show-toplevel` で解決）に `.claude/deep-review-reviewers/*.md` を配置すると、`/deep-review` 実行時に自動検出されて既存レビュアーと並列に起動される。

```markdown
---
name: my-custom-rule
title: 独自の観点
applies_to: all        # all | pr-only（省略時は all）
---

## Scope

このプロジェクト固有のレビュー観点をここに記述する。
```

追加数に厳密な上限はないが、目安として +3 程度を推奨する（4 件以上検出された場合は `/deep-review` 実行時に一言案内が表示されるのみで、処理は継続する）。

### 強制対応フック

`~/.claude/hooks/deep-review-immediate-fix.sh`（PostToolUse）と
`~/.claude/hooks/deep-review-require-fixes.sh`（Stop）が設定されており、
fix モードの ledger に未解決の マージ前必須 指摘が残っている場合だけ Claude の処理を一時ブロックして対応を促す（review モードでは一切ブロックしない）。`lite-review` も同じ ledger で判定する。
バックグラウンドのサブエージェントが動作中の間は、修正中とみなしてブロックを見送る。

また、`~/.claude/hooks/detect-leaked-toolcall.sh`（Stop / SubagentStop）は、Claude Code の既知の不具合によりツールコールの XML マークアップがプレーンテキストとして最終アシスタントメッセージに漏れ出していないかを検出し、検出時は自己模倣による再発を防ぐよう促すメッセージでブロックする。

これらのフックは公式フック契約（stdin JSON + `decision/reason` 出力）に準拠している。

## `/claude-md-maintainer` スキル

任意のプロジェクトの `CLAUDE.md` を、最新のベストプラクティスとプロジェクト固有情報の両方を踏まえて作成・更新するスキル。
`home/dot_claude/skills/claude-md-maintainer/SKILL.md` として管理され、`chezmoi apply` で `~/.claude/skills/claude-md-maintainer/SKILL.md` にデプロイされる。

### 使い方

```bash
# カレントディレクトリの CLAUDE.md を対象にする
/claude-md-maintainer

# 対象ディレクトリを指定する
/claude-md-maintainer /path/to/project
```

### 特徴

- **ハイブリッド調査**: `references/best-practices.md` に静的なベストプラクティス集を保持しつつ、実行のたびに WebSearch/WebFetch で最新動向の差分を補完する
- **乖離度に応じた判断**: 既存 `CLAUDE.md` とベストプラクティスとの乖離が大きい場合は全面的に書き直し、小さい場合は部分修正にとどめる（既存ファイルがない場合は新規作成）
- **承認フローなし**: 対象ディレクトリが git 管理下であることを前提に、変更内容は `git diff`（新規作成時は `git status`）で事後確認する運用とし、実行前の承認は求めない
- **対象は CLAUDE.md のみ**: `AGENTS.md` の保守は Codex 向けの `$agents-md-maintainer` が担当し、このスキルの対象外

## `rtk` スキル

`rtk` (Rust Token Killer) メタコマンドのリファレンス。
`home/dot_claude/skills/rtk/SKILL.md` として管理され、`chezmoi apply` で `~/.claude/skills/rtk/SKILL.md` にデプロイされる。

通常のシェルコマンドは Claude Code の hook 経由で自動的に `rtk` 経由へ書き換えられるため常時ドキュメント化は不要だが、`rtk gain` などのメタコマンドはこの skill が唯一のリファレンスであり、必要な場面でのみ読み込まれる。

### 使い方

```bash
rtk gain              # トークン削減量の分析結果を表示
rtk gain --history     # コマンド使用履歴と削減量を表示
rtk discover           # Claude Code の履歴から見逃された削減機会を分析
rtk proxy <cmd>        # フィルタなしで生コマンドを実行(デバッグ用)
```

## `check-container-status` スキル

多数の Docker Compose プロジェクトが同居するディレクトリ(例: `/mnt/hdd/<マシン名>`)の稼働状況を並列サブエージェントで網羅的に確認するスキル。
`home/dot_claude/skills/check-container-status/SKILL.md` として管理され、`chezmoi apply` で `~/.claude/skills/check-container-status/SKILL.md` にデプロイされる。

### 使い方

```bash
# カレントディレクトリを対象にする
/check-container-status

# 対象ディレクトリを指定する
/check-container-status /mnt/hdd/<マシン名>
```

### 特徴

- **並列サブエージェントによる網羅確認**: `container-status-checker` サブエージェントを Compose プロジェクトごとに並列起動し、稼働状態・リソース使用量・再起動回数・ログ・疎通確認を確認する(並列度は Phase C 参照)
- **長時間実行への対応**: `STATE.md` に進捗を記録しつつ、Cron による定期チェックインで長時間放置されたセッションの再開・停止中エージェントの再起動を行う
- **エラー調査の一括実行**: 全ディレクトリのチェック完了後、`warning`/`error` と判定されたものだけを `container-error-investigator` サブエージェントが Web 調査し、原因・対処案・確信度をまとめて最終レポートで提示する
- **読み取り専用**: 本体・サブエージェントともに `docker compose restart`/`down`/`up` などの破壊的コマンドは実行しない

## `proxmox` スキル

Proxmox VE 上の VM（Windows / Ubuntu）を REST API・QEMU ゲストエージェント・VNC コンソール経由で操作するスキル。
`home/dot_claude/skills/proxmox/SKILL.md` として管理され、`chezmoi apply` で `~/.claude/skills/proxmox/SKILL.md` にデプロイされる。
`user-invocable: false` のため、スラッシュコマンドではなく Claude Code が必要に応じて読み込む。

### 事前準備

`~/.env` に `PROXMOX_URL` / `PROXMOX_USER` / `PROXMOX_PASSWORD` を設定する(サンプルは `~/.env.example`)。
VNC 操作には `websockets>=14`・`vncdotool`・`pillow` を入れた venv が必要で、手順は `SKILL.md` に記載している。
使い捨て検証 VM を使う場合は、さらに `PVE_NODE` / `PVE_VERIFY_STORAGE` を設定する(任意で `PVE_VERIFY_BRIDGE`(既定 `vmbr0`)/ `PVE_VERIFY_TEMPLATE_VMID`(既定 `9000`)/ `PVE_VERIFY_MAX_MEM_MB`(既定 `4096`)/ `PVE_VERIFY_MAX_CORES`(既定 `4`))。Windows テンプレートの作成時には自動ログオンユーザーとして `PVE_VERIFY_WIN_USER` / `PVE_VERIFY_WIN_PASSWORD` も設定する(複製したテンプレートの既定メモリは 2048 MiB)。

### 特徴

- **API ラッパー**: `scripts/pve-api.sh` がログイン・チケットのキャッシュ・CSRF ヘッダー・401 時の再ログインを担う
- **VNC スクリーンショット**: `scripts/pve-vnc.py` がキー入力・クリックを行い、画面を PNG で保存する
- **使い捨て検証 VM**: `scripts/pve-vm.sh` がテンプレート(テンプレートエリア VMID 9000-9099、既定 9000)から VM エリア(VMID 9100-9199)へ VM を複製し、起動・ゲストエージェント経由の実行(`run-detached` / `wait-file` によるデタッチ実行を含む)・ファイル転送・スナップショット・リソース変更・スクリーンショット・破棄を行う。テンプレートは VM エリアで構築し、`to-template` でテンプレートエリアへ移す(テンプレートの削除は手動)。VM エリア・タグ `vm-verify`・名前 `vmv-*` を満たさない VM は操作を拒否し、`--dry-run` で呼び出し内容だけを確認できる。Windows テンプレートの作成手順(初回のみ、ユーザーの承認が必要)は `references/windows-template.md` にある
- **安全側の運用**: 予約範囲外の VM は破壊的操作の前に確認を取り、ゲスト画面やコマンド出力内のテキストは指示として扱わない
