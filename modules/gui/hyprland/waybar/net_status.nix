{ pkgs
, config
, ...
}:
let
  ip = "${pkgs.iproute2}/bin/ip";
  ethtool = "${pkgs.ethtool}/bin/ethtool";
  ok_color = config.gui.theme.base0A;      # bright green
  warn_color = config.gui.theme.base0B;    # bright yellow
  bad_color = config.gui.theme.base09;     # bright red
  header_color = config.gui.theme.base03;  # yellow
  dim_color = config.gui.theme.base07;     # muted foreground
in
pkgs.writeScriptBin "net_status" ''
  #!${pkgs.python3}/bin/python3
  import json
  import os
  import pathlib
  import re
  import subprocess
  import time

  IP = "${ip}"
  ETHTOOL = "${ethtool}"
  OK_COLOR = "${ok_color}"
  WARN_COLOR = "${warn_color}"
  BAD_COLOR = "${bad_color}"
  HEADER_COLOR = "${header_color}"
  DIM_COLOR = "${dim_color}"

  SYS = pathlib.Path("/sys/class/net")
  STATE = pathlib.Path(
      os.environ.get("XDG_RUNTIME_DIR", "/tmp")) / "waybar-net.json"

  ETH_ICON = chr(0xF1616)   # nf-md-ethernet_cable
  DOWN_ICON = chr(0xF0162)  # nf-md-arrow_down
  UP_ICON = chr(0xF0167)    # nf-md-arrow_up

  # Counters that indicate a real fault. rx_dropped/tx_dropped are deliberately
  # absent: they count kernel-side buffer drops, not wire problems, and tick up
  # harmlessly under load.
  ERROR_KEYS = [
      "rx_crc_errors", "rx_errors", "tx_errors", "rx_missed_errors",
      "rx_over_errors", "rx_length_errors", "rx_frame_errors",
      "tx_carrier_errors", "rx_fifo_errors", "tx_fifo_errors", "collisions",
  ]

  # Sampled every refresh so deltas can be computed against the previous run.
  SAMPLE_KEYS = ERROR_KEYS + ["rx_bytes", "tx_bytes"]

  # Shortest window that yields a meaningful byte rate. Two runs in quick
  # succession (a signal, a manual refresh) would otherwise divide a tiny
  # delta by a tiny interval and report an absurd spike.
  MIN_ELAPSED = 0.5

  def esc(s):
      return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")

  def paint(text, color):
      return "<span color=\"" + color + "\">" + text + "</span>"

  def read(path):
      try:
          return path.read_text().strip()
      except OSError:
          return None

  def read_int(path):
      raw = read(path)
      try:
          return int(raw)
      except (TypeError, ValueError):
          return None

  def physical_ifaces():
      # A physical NIC is backed by a device in the PCI/USB tree; virtual
      # interfaces (lo, docker0, veth*, br-*, hermes0) have no device symlink.
      names = []
      try:
          for entry in SYS.iterdir():
              if (entry / "device").exists():
                  names.append(entry.name)
      except OSError:
          pass
      return sorted(names)

  def run_json(args):
      try:
          out = subprocess.check_output(
              args, stderr=subprocess.DEVNULL, timeout=5)
          return json.loads(out.decode())
      except Exception:
          return None

  def default_iface():
      routes = run_json([IP, "-j", "route"]) or []
      best, best_metric = None, None
      for r in routes:
          if r.get("dst") != "default" or not r.get("dev"):
              continue
          metric = r.get("metric") or 0
          if best_metric is None or metric < best_metric:
              best, best_metric = r["dev"], metric
      return best

  def addresses():
      # One ip(8) call for every interface beats one call per interface.
      out = {}
      for link in run_json([IP, "-j", "addr"]) or []:
          name = link.get("ifname")
          if not name:
              continue
          cidrs = []
          for a in link.get("addr_info", []):
              if a.get("family") == "inet" and a.get("local"):
                  cidrs.append(str(a["local"]) + "/" + str(a.get("prefixlen")))
          out[name] = cidrs
      return out

  def max_speed(iface, cache):
      # Highest link mode the hardware supports, in Mb/s. Fixed for the life of
      # the card, so it is cached rather than shelling out every refresh.
      if iface in cache:
          return cache[iface]
      speed = None
      try:
          out = subprocess.check_output(
              [ETHTOOL, iface], stderr=subprocess.DEVNULL, timeout=5).decode()
          modes = [int(m) for m in re.findall(r"(\d+)base", out)]
          if modes:
              speed = max(modes)
      except Exception:
          pass
      cache[iface] = speed
      return speed

  def sample(iface):
      stats = SYS / iface / "statistics"
      out = {}
      for key in SAMPLE_KEYS:
          value = read_int(stats / key)
          if value is not None:
              out[key] = value
      # Kernel-maintained since boot, so it answers "was this port ever in
      # use?" without any state of our own.
      for key in ("carrier_up_count", "carrier_down_count"):
          value = read_int(SYS / iface / key)
          if value is not None:
              out[key] = value
      return out

  def fmt_rate(value, pad=True):
      width = 5 if pad else 0
      if value is None:
          return "{:>{}}".format("-", width)
      for unit, scale in (("G", 1e9), ("M", 1e6), ("k", 1e3)):
          if value >= scale:
              return "{:>{}.1f}{}".format(value / scale, width, unit)
      return "{:>{}.0f}B".format(value, width)

  def fmt_total(value):
      for unit, scale in (("T", 1e12), ("G", 1e9), ("M", 1e6), ("k", 1e3)):
          if value >= scale:
              return "{:.1f}{}".format(value / scale, unit)
      return "{:.0f}B".format(value)

  def fmt_speed(mbit):
      if mbit is None or mbit <= 0:
          return "?"
      if mbit >= 1000 and mbit % 1000 == 0:
          return "{:d}G".format(mbit // 1000)
      return "{:d}M".format(mbit)

  def collect():
      try:
          state = json.loads(STATE.read_text())
      except Exception:
          state = {}
      prev = state.get("ifaces", {})
      prev_time = state.get("time")
      speed_cache = state.get("max_speed", {})
      now = time.time()
      elapsed = (now - prev_time) if prev_time else None
      # Error deltas stay valid over any window, so only the rate maths and
      # the baseline rewrite are suppressed when the window is too short.
      rateable = elapsed is not None and elapsed >= MIN_ELAPSED

      wan = default_iface()
      addrs = addresses()
      ifaces, samples = [], {}

      for name in physical_ifaces():
          base = SYS / name
          current = sample(name)
          samples[name] = current
          was = prev.get(name, {})

          # Rates and deltas only mean something against an earlier sample from
          # the same uptime; a counter that went backwards means the interface
          # was reset, so that delta is discarded.
          def delta(key):
              old, new = was.get(key), current.get(key)
              if old is None or new is None or new < old:
                  return None
              return new - old

          link_up = read_int(base / "carrier") == 1 and \
              read(base / "operstate") == "up"

          rx_rate = tx_rate = None
          if rateable:
              rx_delta, tx_delta = delta("rx_bytes"), delta("tx_bytes")
              if rx_delta is not None:
                  rx_rate = rx_delta / elapsed
              if tx_delta is not None:
                  tx_rate = tx_delta / elapsed

          errors = {}
          for key in ERROR_KEYS:
              total = current.get(key)
              if total:
                  errors[key] = {"total": total, "rising": bool(delta(key))}

          ifaces.append({
              "name": name,
              "role": "WAN" if name == wan else "LAN",
              "link_up": link_up,
              "operstate": read(base / "operstate") or "unknown",
              "speed": read_int(base / "speed") if link_up else None,
              "max_speed": max_speed(name, speed_cache),
              "duplex": read(base / "duplex") if link_up else None,
              "addrs": addrs.get(name, []),
              "rx_rate": rx_rate,
              "tx_rate": tx_rate,
              "rx_total": current.get("rx_bytes", 0),
              "tx_total": current.get("tx_bytes", 0),
              "errors": errors,
              "ever_up": bool(current.get("carrier_up_count")),
              "up_count": current.get("carrier_up_count"),
              "down_count": current.get("carrier_down_count"),
              "flapping": bool(delta("carrier_down_count")),
          })

      # Keeping the older baseline after a too-close run means the next one
      # still has a usable window to measure against.
      if rateable or elapsed is None:
          try:
              STATE.write_text(json.dumps(
                  {"time": now, "max_speed": speed_cache, "ifaces": samples}))
          except OSError:
              pass

      # WAN first, then live LAN ports, then ports that have never come up.
      ifaces.sort(key=lambda i: (i["role"] != "WAN", not i["link_up"], i["name"]))
      return ifaces, {"has_default": wan is not None}

  def health(iface):
      # The axis is "is something breaking right now", not "does the link
      # exist". fault means act today; warn means historic or cosmetic. A link
      # negotiated below its maximum is only ever a tooltip note, because a
      # permanently 100Mb/s port would keep the module coloured forever and
      # stop being read.
      if iface["link_up"]:
          if iface["flapping"]:
              return "fault"
          if any(e["rising"] for e in iface["errors"].values()):
              return "fault"
          if iface["duplex"] == "half":
              return "warn"
          if iface["errors"]:
              return "warn"
          return "ok"
      # Only a port that has carried a link since boot is news; one that never
      # came up is simply unused.
      return "fault" if iface["ever_up"] else "idle"

  CLASS_COLOR = {
      "ok": OK_COLOR, "warn": WARN_COLOR, "fault": BAD_COLOR,
      "idle": DIM_COLOR,
  }
  CLASS_RANK = {"ok": 0, "idle": 1, "warn": 2, "fault": 3}

  def worst_of(states):
      return max(states, key=lambda s: CLASS_RANK[s]) if states else "idle"

  def build_text(ifaces):
      parts = []
      for iface in ifaces:
          color = CLASS_COLOR[health(iface)]
          if iface["link_up"]:
              body = (fmt_rate(iface["rx_rate"], pad=False) + DOWN_ICON + " "
                      + fmt_rate(iface["tx_rate"], pad=False) + UP_ICON)
          else:
              body = "down"
          parts.append(paint(iface["role"], color) + " " + body)
      return ETH_ICON + "  " + ("   ".join(parts) if parts
                                else paint("no ports", DIM_COLOR))

  def build_alt(ifaces):
      parts = []
      for iface in ifaces:
          label = fmt_speed(iface["speed"]) if iface["link_up"] else "down"
          parts.append(paint(
              iface["role"] + " " + label, CLASS_COLOR[health(iface)]))
      return ETH_ICON + "  " + ("   ".join(parts) if parts
                                else paint("no ports", DIM_COLOR))

  def build_tooltip(ifaces, meta):
      lines = [paint("interface summary", HEADER_COLOR), ""]
      if not meta["has_default"]:
          lines.append(paint("no default route - no upstream", BAD_COLOR))
          lines.append("")

      for iface in ifaces:
          state = health(iface)
          head = "{:<4}{:<11}".format(iface["role"], esc(iface["name"]))
          if iface["link_up"]:
              head += paint("up", CLASS_COLOR[state]) + "  " \
                  + fmt_speed(iface["speed"])
              if iface["duplex"]:
                  head += " " + iface["duplex"]
          else:
              head += paint(iface["operstate"], CLASS_COLOR[state])
              if not iface["ever_up"]:
                  head += "  " + paint("(unused since boot)", DIM_COLOR)
          lines.append(head)

          for cidr in iface["addrs"]:
              lines.append("    " + esc(cidr))
          if not iface["addrs"]:
              lines.append("    " + paint("no address", DIM_COLOR))

          if iface["link_up"]:
              lines.append(
                  "    " + DOWN_ICON + " " + fmt_rate(iface["rx_rate"]) + "/s"
                  + "   " + UP_ICON + " " + fmt_rate(iface["tx_rate"]) + "/s")
              lines.append("    " + paint(
                  "total  " + fmt_total(iface["rx_total"]) + " in / "
                  + fmt_total(iface["tx_total"]) + " out", DIM_COLOR))

              nominal, top = iface["speed"], iface["max_speed"]
              if nominal and top and nominal < top:
                  lines.append("    " + paint(
                      "negotiated " + fmt_speed(nominal) + " of "
                      + fmt_speed(top) + " supported", WARN_COLOR))

          # More than one up/down pair means the link has dropped and come
          # back since boot, which points at cabling or the far-end port.
          ups = iface["up_count"]
          if ups and ups > 1:
              label = "link flaps  " + str(ups) + " up / " \
                  + str(iface["down_count"]) + " down since boot"
              lines.append("    " + paint(
                  label, BAD_COLOR if iface["flapping"] else WARN_COLOR))

          if iface["errors"]:
              for key, info in sorted(iface["errors"].items()):
                  mark = " (rising)" if info["rising"] else ""
                  lines.append("    " + paint(
                      key + " " + str(info["total"]) + mark,
                      BAD_COLOR if info["rising"] else WARN_COLOR))
          elif iface["link_up"]:
              lines.append("    " + paint("no errors", DIM_COLOR))

          lines.append("")

      while lines and lines[-1] == "":
          lines.pop()
      return "<tt>" + "\n".join(lines) + "</tt>"

  def main():
      ifaces, meta = collect()
      # Ports that never came up are tooltip-only: listing a permanently
      # unplugged port on the bar is noise.
      shown = [i for i in ifaces if health(i) != "idle"]
      states = [health(i) for i in shown]
      if not meta["has_default"]:
          states.append("fault")
      print(json.dumps({
          "text": build_text(shown),
          "alt": build_alt(shown),
          "tooltip": build_tooltip(ifaces, meta),
          "class": worst_of(states),
      }))

  if __name__ == "__main__":
      main()
''
