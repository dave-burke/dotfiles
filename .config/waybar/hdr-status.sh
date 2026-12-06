#!/usr/bin/env bash

set -uo pipefail

output_name=${WAYBAR_OUTPUT_NAME:-}

print_status() {
    local outputs

    if ! outputs=$(swaymsg -t get_outputs 2>/dev/null); then
        jq -cn '{text: "HDR ?", class: "unknown", tooltip: "Could not query Sway outputs"}'
        return
    fi

    jq -cn --argjson outputs "$outputs" --arg output "$output_name" '
        (
            ($outputs | map(select(.active and .name == $output))) +
            ($outputs | map(select(.active and .focused))) +
            ($outputs | map(select(.active)))
        )[0] // null
        | . as $o
        | if $o == null then
            {text: "HDR ?", class: "unknown", tooltip: "No active Sway output found"}
          elif ($o.features.hdr // false) | not then
            {text: "HDR n/a", class: "unsupported", tooltip: "\($o.name): HDR not supported"}
          elif $o.hdr // false then
            {text: "HDR on", class: "enabled", tooltip: "\($o.name): HDR enabled"}
          else
            {text: "HDR off", class: "disabled", tooltip: "\($o.name): HDR disabled"}
          end
    '
}

print_status

stdbuf -oL swaymsg -m -t subscribe '["output"]' 2>/dev/null |
    while IFS= read -r _; do
        print_status
    done
