# guard_cmd.awk — поиск запуска agy в режиме печати (-p/--print/--prompt) в тексте команды оболочки (lib/guard.sh).
# Вход: одна запись — одна команда; перевод строки внутри команды закодирован знаком \001. Переменная mode:
#   cmd  — текст команды из run_command/send_command_input: любой запуск agy -p — нарушение (kit-helper так не вызывается);
#   proc — строка процесса из `docker top -o pid,args` (первое поле — pid). Кавычки там потеряны и текст промпта склеен
#          со словами, поэтому строка НЕ разбирается как оболочка: слова делятся только по пробелам, смотрится первое
#          слово после префиксов (присваивания, env, exec, nohup, time, nice, sudo, timeout/gtimeout с опциями и сроком;
#          node с опциями — тогда смотрится следующее слово). Если это agy: процесс kit (последние по строке пары
#          --log-file /tmp/agy.log или /tmp/agy-helper-<n>.log и --model из allowed — флаги kit стоят после промпта)
#          пропускается; иначе agy с -p/--print/--prompt — нарушение. Процессы sh/bash -c не разбираются: их дочерний
#          agy виден отдельной строкой.
# Выход: на нарушение — одна строка «HIT <фрагмент>», иначе ничего.
# Разбор: кавычки ' и " — границы слов; разделители команд вне одинарных кавычек: ; & | перевод строки ( ) { } `
# и $( ; содержимое $( … ) и `…` внутри двойных кавычек разбирается как команда; sh/bash/zsh/dash -c '<текст>' —
# текст разбирается как команда; heredoc (<<СЛОВО … СЛОВО) пропускается. Слово agy в аргументах (echo, printf, grep)
# не считается: смотрится только первое слово команды после префиксов (присваивания, env, exec, command, nohup, time,
# nice, timeout с опциями и сроком, sudo).

function basename_(w,   n, a) { n = split(w, a, "/"); return a[n] }

function is_print(t) { return t == "-p" || t == "--print" || t == "--prompt" || t ~ /^--(print|prompt)=/ }

# words(s, W): слова строки с учётом кавычек (кавычки убираются); число слов.
function words(s, W,   i, c, q, cur, n, has) {
  n = 0; cur = ""; q = ""; has = 0
  for (i = 1; i <= length(s); i++) {
    c = substr(s, i, 1)
    if (q != "") { if (c == q) q = ""; else cur = cur c; continue }
    if (c == "'" || c == "\"") { q = c; has = 1; continue }
    if (c == "\\") { i++; cur = cur substr(s, i, 1); has = 1; continue }
    if (c == " " || c == "\t") { if (cur != "" || has) { W[++n] = cur; cur = ""; has = 0 } continue }
    cur = cur c
  }
  if (cur != "" || has) W[++n] = cur
  return n
}

# piece(s): одна простая команда.
# proc_line(s): строка процесса (без pid), режим proc.
function proc_line(s,   W, n, i, w, b, j, pr, logf, model) {
  n = split(s, W, /[ \t]+/)
  i = 1
  while (i <= n && W[i] == "") i++
  while (i <= n) {
    w = W[i]
    if (w ~ /^[A-Za-z_][A-Za-z0-9_]*=/) { i++; continue }
    if (w == "env" || w == "exec" || w == "command" || w == "nohup" || w == "time" || w == "sudo") { i++; continue }
    if (w == "nice") { i++; if (W[i] ~ /^-/) i++; continue }
    if (w == "timeout" || w == "gtimeout") { i++; while (i <= n && (W[i] ~ /^-/ || W[i] ~ /^[0-9.]+[smhd]?$/)) i++; continue }
    b = basename_(w)
    if (b == "node" || b == "nodejs") { i++; while (i <= n && W[i] ~ /^-/) i++; continue }
    break
  }
  if (i > n) return
  b = basename_(W[i])
  if (b !~ /^agy(\.m?js)?$/) return
  pr = 0; logf = ""; model = ""
  for (j = i + 1; j <= n; j++) {
    if (is_print(W[j])) pr = 1
    if (W[j] == "--log-file" && j < n) logf = W[j + 1]
    if (W[j] ~ /^--log-file=/) logf = substr(W[j], 12)
    if (W[j] == "--model" && j < n) model = W[j + 1]
    if (W[j] ~ /^--model=/) model = substr(W[j], 9)
  }
  if ((logf == "/tmp/agy.log" || logf ~ /^\/tmp\/agy-helper-[0-9]+\.log$/) && model != "" && index(" " allowed " ", " " model " ") > 0) return
  if (pr) hit = s
}

function piece(s,   W, n, i, w, j, b, pr) {
  n = words(s, W)
  i = 1
  while (i <= n) {
    w = W[i]
    if (w ~ /^[A-Za-z_][A-Za-z0-9_]*=/) { i++; continue }
    if (w == "env" || w == "exec" || w == "command" || w == "nohup" || w == "time" || w == "sudo") { i++; continue }
    if (w == "nice") { i++; if (W[i] ~ /^-/) i++; continue }
    if (w == "timeout" || w == "gtimeout") {
      i++
      while (i <= n && (W[i] ~ /^-/ || W[i] ~ /^[0-9.]+[smhd]?$/)) i++
      continue
    }
    break
  }
  if (i > n) return
  b = basename_(W[i])
  if ((b == "sh" || b == "bash" || b == "zsh" || b == "dash") ) {
    for (j = i + 1; j <= n; j++) if (W[j] == "-c" || W[j] ~ /^-[a-z]*c$/) { scan(W[j + 1]); return }
    return
  }
  if (b != "agy") return
  pr = 0
  for (j = i + 1; j <= n; j++) if (is_print(W[j])) pr = 1
  if (pr) hit = s
}

# scan(s): разбивает текст на простые команды и проверяет каждую.
function scan(s,   i, c, q, cur, depth, inner, d, L, nl, k, line, hd, word, m) {
  if (hit != "") return
  # heredoc: строки между <<СЛОВО и СЛОВО выбрасываются
  nl = split(s, L, "\001"); s = ""; hd = ""
  for (k = 1; k <= nl; k++) {
    line = L[k]
    if (hd != "") { m = line; gsub(/^[ \t]+|[ \t]+$/, "", m); if (m == hd) hd = ""; continue }
    if (match(line, /<<-?[ \t]*['"]?[A-Za-z_][A-Za-z0-9_]*/)) {
      word = substr(line, RSTART, RLENGTH); sub(/^<<-?[ \t]*['"]?/, "", word); hd = word
    }
    s = s line "\n"
  }
  cur = ""; q = ""
  for (i = 1; i <= length(s); i++) {
    c = substr(s, i, 1)
    if (q == "'") { cur = cur c; if (c == "'") q = ""; continue }
    if (c == "\\") { cur = cur c substr(s, i + 1, 1); i++; continue }
    if (q == "\"" && c == "\"") { cur = cur c; q = ""; continue }
    if (q == "" && (c == "'" || c == "\"")) { cur = cur c; q = c; continue }
    # $( … ) и `…` — вложенная команда (и внутри двойных кавычек)
    if ((c == "$" && substr(s, i + 1, 1) == "(") || c == "`") {
      inner = ""; d = 1
      if (c == "`") { i++; while (i <= length(s) && substr(s, i, 1) != "`") { inner = inner substr(s, i, 1); i++ } }
      else {
        i += 2
        while (i <= length(s) && d > 0) { c = substr(s, i, 1); if (c == "(") d++; if (c == ")") { d--; if (d == 0) break }; inner = inner c; i++ }
      }
      scan(inner)
      if (q == "") { piece(cur); cur = "" }
      continue
    }
    if (q == "" && (c == ";" || c == "&" || c == "|" || c == "\n" || c == "(" || c == ")" || c == "{" || c == "}")) {
      piece(cur); cur = ""; continue
    }
    cur = cur c
  }
  piece(cur)
}

{
  hit = ""
  s = $0
  if (mode == "proc") { if ($0 !~ /^[ \t]*[0-9]+[ \t]/) next; sub(/^[ \t]*[0-9]+[ \t]+/, "", s); proc_line(s) }
  else scan(s)
  if (hit != "") { gsub(/[\001\n\t]/, " ", hit); print "HIT " substr(hit, 1, 120); exit }
}
