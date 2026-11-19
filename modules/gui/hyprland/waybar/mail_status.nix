{ pkgs
, config
, ...
}:
let
  header_color = config.gui.theme.base03;
in
pkgs.writeScriptBin "mail_status" ''
  #!${pkgs.python3}/bin/python3
  import datetime as dt
  import email.utils
  import os, json, re, subprocess, sys

  HEADER_COLOR = "${header_color}"
  MAX_LINES = 15            # cap how many unread headers the tooltip lists
  SENDER_WIDTH = 16
  SUBJECT_WIDTH = 46
  ELLIPSIS = chr(0x2026)

  def run_out(args):
      try:
          return subprocess.check_output(args, stderr=subprocess.DEVNULL).decode().strip()
      except (subprocess.CalledProcessError, FileNotFoundError):
          return None

  def esc(s):
      return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")

  def head(s):
      # The only colour in the tooltip: the theme's accent on the group header.
      # Everything else keeps the tooltip foreground, because this theme has no
      # mid grey and base08 lands at ~1.5:1 against the tooltip background.
      return f"<span color=\"{HEADER_COLOR}\">{s}</span>"

  def nm_count(query):
      # --exclude=false counts even messages in excluded folders (if you use them)
      return run_out(["notmuch", "count", "--exclude=false", query])

  def account_of(tags):
      for tag in tags:
          m = re.match(r"account[:/](.+)$", tag)
          if m:
              return m.group(1)
      return None

  def auto_accounts_from_tags():
      tags_raw = run_out(["notmuch", "search", "--output=tags", "tag:unread"])
      if not tags_raw:
          return {}
      accounts = {}
      for line in tags_raw.splitlines():
          tag = line.strip()
          # Some notmuch versions just print the tag; be robust if it ever prints "tag:foo"
          tag = tag[4:] if tag.startswith("tag:") else tag
          name = account_of([tag])
          if name:
              accounts[name] = f'tag:"{tag}"'
      return accounts

  def load_account_queries():
      env = os.getenv("NOTMUCH_QUERIES")
      if env:
          try:
              obj = json.loads(env)
              # ensure values are strings
              return {str(k): str(v) for k, v in obj.items()}
          except Exception:
              pass
      # fallback to auto-detection from tags
      return auto_accounts_from_tags()

  def collect_messages(node, out):
      # "notmuch show" nests threads as [[message, [replies]], ...] and uses a
      # bare null for a message that exists in the thread but did not match the
      # query, so recurse over every list and keep only real message objects.
      if isinstance(node, dict):
          if "headers" in node:
              out.append(node)
          return
      if isinstance(node, list):
          for child in node:
              collect_messages(child, out)

  def unread_messages(limit):
      # Two steps on purpose: ask search for the newest N message ids so that a
      # mailbox with thousands unread never makes waybar parse thousands of
      # header blobs every tick, then fetch headers for just those.
      ids_raw = run_out(["notmuch", "search", "--exclude=false", "--sort=newest-first",
                         f"--limit={limit}", "--output=messages", "tag:unread"])
      if not ids_raw:
          return []
      terms = []
      for line in ids_raw.splitlines():
          mid = line.strip()
          mid = mid[3:] if mid.startswith("id:") else mid
          # A quote inside a Message-ID would break the query; such ids do not
          # occur in practice, so drop them rather than mangle the whole query.
          if mid and "\"" not in mid:
              terms.append(f"id:\"{mid}\"")
      if not terms:
          return []
      raw = run_out(["notmuch", "show", "--format=json", "--body=false",
                     "--entire-thread=false", " or ".join(terms)])
      if not raw:
          return []
      try:
          tree = json.loads(raw)
      except ValueError:
          return []
      msgs = []
      collect_messages(tree, msgs)
      # show walks thread structure, not date order, so re-sort newest first.
      msgs.sort(key=lambda m: m.get("timestamp") or 0, reverse=True)
      return msgs[:limit]

  def fmt_time(ts):
      try:
          when = dt.datetime.fromtimestamp(ts)
      except (OverflowError, OSError, TypeError, ValueError):
          return "     "
      # Both branches are five columns wide so the sender column stays aligned.
      if when.date() == dt.date.today():
          return when.strftime("%H:%M")
      return when.strftime("%d.%m")

  def clip(s, width):
      s = " ".join(s.split())
      if len(s) <= width:
          return s.ljust(width)
      return s[:width - 1] + ELLIPSIS

  def sender(headers):
      name, addr = email.utils.parseaddr(headers.get("From", ""))
      return name or addr or "(unknown sender)"

  def fmt_msg(msg):
      headers = msg.get("headers") or {}
      when = fmt_time(msg.get("timestamp"))
      who = esc(clip(sender(headers), SENDER_WIDTH))
      what = esc(clip(headers.get("Subject") or "(no subject)", SUBJECT_WIDTH).rstrip())
      return f"  {when}  {who}  {what}"

  def build_tooltip(total, per, msgs):
      lines = []
      if per:
          groups = {}
          for msg in msgs:
              groups.setdefault(account_of(msg.get("tags") or []) or "other", []).append(msg)
          names = set(per) | set(groups)
          for name in sorted(names, key=lambda k: (-(per.get(k, len(groups.get(k, [])))), k)):
              shown = groups.get(name, [])
              cnt = per.get(name, len(shown))
              if cnt == 0:
                  continue
              lines.append(head(f"{esc(name)}: {cnt}"))
              lines.extend(fmt_msg(msg) for msg in shown)
              if cnt > len(shown):
                  lines.append(f"  +{cnt - len(shown)} more")
      else:
          lines.append(head(f"Unread: {total}"))
          lines.extend(fmt_msg(msg) for msg in msgs)
          if total > len(msgs):
              lines.append(f"  +{total - len(msgs)} more")
      if not lines:
          # Counts said there is unread mail but the header fetch came back
          # empty; still say how much rather than show an empty tooltip.
          lines = [head(f"Unread: {total}")]
      return "<tt>" + "\n".join(lines) + "</tt>"

  def main():
      total_s = nm_count("tag:unread")
      if not total_s:
          print(json.dumps({"text": ""}))
          sys.exit(0)
      try:
          total = int(total_s)
      except ValueError:
          total = 0

      if total == 0:
          print(json.dumps({"text": ""}))
          sys.exit(0)

      accounts = load_account_queries()
      per = {}
      for name, q in accounts.items():
          c = nm_count(f"tag:unread and ({q})")
          try:
              per[name] = int(c) if c is not None else 0
          except ValueError:
              per[name] = 0

      msgs = unread_messages(MAX_LINES)

      text = f"{total}"
      print(json.dumps({"text": text, "tooltip": build_tooltip(total, per, msgs)}))

  if __name__ == "__main__":
      main()
''
