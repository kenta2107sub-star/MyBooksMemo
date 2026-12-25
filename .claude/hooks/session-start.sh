#!/bin/bash
# Claude Code の開始時に、workers/ の依存が package-lock.json と合っているかを確かめる。
# .claude/settings.json の SessionStart フックから呼ぶ。
#   クラウド（CLAUDE_CODE_REMOTE が true）: 違うときに npm ci で入れる
#   Mac: 違うときに知らせるだけで、何も変えない
# どの場合も終了コード 0 で終え、セッションを止めない。
#
# フックはサンドボックスの外で動く。サンドボックスの中から書き換えられないように、
# 書き込みが禁止されている .claude/hooks/ に置く。

cd "$CLAUDE_PROJECT_DIR/workers" 2>/dev/null || {
  echo "workers/ へ移動できず、依存を確かめられなかった"
  exit 0
}

# 0=一致 / 3=違う / それ以外=確かめられなかった
check() {
  node -e '
    const fs = require("fs");
    const read = (file) => JSON.parse(fs.readFileSync(file, "utf8")).packages;
    const want = read("package-lock.json");
    let have;
    // npm が残す導入の記録。無いか壊れていれば、入れ直しが要る
    try { have = read("node_modules/.package-lock.json"); } catch {}
    if (!have) process.exit(3);

    const allows = (list, value) => !list || list.includes(value) ||
      (list.every((item) => item[0] === "!") && !list.includes("!" + value));
    const forThisMachine = (p) => (p.os || p.cpu) &&
      allows(p.os, process.platform) && allows(p.cpu, process.arch);

    const differs = Object.keys(have).some((key) => !want[key] ||
      want[key].version !== have[key].version ||
      want[key].integrity !== have[key].integrity || !fs.existsSync(key));
    // 任意の依存は、この OS と CPU 用のものだけを必須とみなす。
    // musl 用は npm の版によって入らないので数えない
    const missing = Object.keys(want).some((key) => key && !have[key] && !/musl/.test(key) &&
      (!(want[key].optional || want[key].devOptional) || forThisMachine(want[key])));
    process.exit(differs || missing ? 3 : 0);
  ' 2>/dev/null
}

check
case $? in
  0) exit 0 ;;
  3) ;;
  *)
    echo "workers/ の依存を確かめられなかった（node が見つからないか、package-lock.json を読めない）"
    exit 0
    ;;
esac

if [ "$CLAUDE_CODE_REMOTE" = "true" ]; then
  log=/tmp/workers-npm-ci.log
  if npm ci >"$log" 2>&1 && check; then
    echo "workers/ の依存を npm ci で入れた"
  else
    echo "workers/ の npm ci が失敗したか、足りない依存がある。ログ: $log"
  fi
else
  echo "workers/ の依存が package-lock.json と違う。workers/ の検査の前に npm ci を実行する"
fi
exit 0
