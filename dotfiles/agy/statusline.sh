#!/usr/bin/env bash
set -u

exec /run/current-system/sw/bin/jq -Rrs --arg home "${HOME:-}" '
  def fmt_fixed($n; $dec):
    (($n // 0) | tonumber | if . < 0 then 0 else . end) as $v |
    ([range(0; $dec)] | reduce .[] as $i (1; . * 10)) as $mul |
    (($v * $mul + 0.5) | floor | tostring) as $s |
    (if ($s | length) <= $dec then ("0" * ($dec + 1 - ($s | length))) + $s else $s end) as $padded |
    if $dec == 0 then
      $padded
    else
      $padded[0:($padded | length) - $dec] + "." + $padded[($padded | length) - $dec:]
    end;

  def fmt_tok:
    ((. // 0) | tonumber | if . < 0 then 0 else . end) as $n |
    if $n < 1000 then ($n | floor | tostring)
    elif $n < 10000 then (fmt_fixed($n / 1000; 1) + "k")
    elif $n == 262144 then "256k"
    elif $n < 1000000 then (((($n / 1000) + 0.5) | floor | tostring) + "k")
    elif $n < 10000000 then (fmt_fixed($n / 1000000; 1) + "M")
    else (((($n / 1000000) + 0.5) | floor | tostring) + "M")
    end;

  def short_home($h):
    if ($h != "") and (. == $h) then "~"
    elif ($h != "") and startswith($h + "/") then "~" + .[($h | length):]
    else .
    end;

  (try fromjson catch null) as $d |
  if ($d | type) != "object" then
    empty
  else
    "\u001b[90m" as $GRAY |
    "\u001b[33m" as $YELLOW |
    "\u001b[31m" as $RED |
    "\u001b[0m"  as $RST |

    ($d.workspace.current_dir // $d.cwd // "" | short_home($home)) as $dir |
    (if ($d.vcs.branch // "") != "" then
       " (" + $d.vcs.branch + (if $d.vcs.dirty == true then "*" else "" end) + ")"
     else "" end) as $branch |
    ($dir + $branch) as $line1_plain |

    (($d.context_window.total_input_tokens // 0) | fmt_tok) as $in_tok |
    (($d.context_window.total_output_tokens // 0) | fmt_tok) as $out_tok |
    (if ($d.cost.total_usd | type) == "number" then
       " $" + fmt_fixed($d.cost.total_usd; 3)
     else "" end) as $cost_str |

    ($d.context_window.used_percentage // 0 | tonumber | if . < 0 then 0 else . end) as $pct |
    (($d.context_window.context_window_size // 0) | tonumber | if . < 0 then 0 else . end) as $ctx_size |
    (if $pct >= 90 then $RED elif $pct >= 70 then $YELLOW else $GRAY end) as $pct_color |
    (fmt_fixed($pct; 1) + "%" + (if $ctx_size > 0 then "/" + ($ctx_size | fmt_tok) else "" end)) as $ctx_str |
    (if ($d.cycle_mode // "") != "" then " (" + $d.cycle_mode + ")" else "" end) as $mode_str |

    ("↑" + $in_tok + " ↓" + $out_tok + $cost_str + " " + $ctx_str + $mode_str) as $left_plain |
    ($GRAY + "↑" + $in_tok + " ↓" + $out_tok + $cost_str + " " + $pct_color + $ctx_str + $GRAY + $mode_str) as $left_ansi |

    ($d.model.display_name // $d.model.id // "") as $raw_model |
    ($d.model.effort // "") as $effort |
    (if $raw_model == "" then
       ""
     elif $effort != "" then
       ((" (" + $effort + ")") | ascii_downcase) as $suf |
       (if ($raw_model | ascii_downcase | endswith($suf)) then
          $raw_model[0:($raw_model | length) - ($suf | length)]
        else
          $raw_model
        end) + " • " + $effort
     else
       $raw_model
     end) as $right_plain |

    ((($d.terminal_width // 80) | tonumber | floor) - 2) as $w |
    (if $right_plain == "" then
       ""
     else
       ($w - ($left_plain | length) - ($right_plain | length)) as $raw_gap |
       (if $raw_gap >= 2 then (" " * $raw_gap) else " " end) + $right_plain
     end) as $right_padded |

    ($GRAY + $line1_plain + $RST),
    ($left_ansi + $right_padded + $RST)
  end
'
