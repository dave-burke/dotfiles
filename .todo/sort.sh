#!/bin/sh

set -e

keys=""

while getopts "padtc" opt; do
	case $opt in
		p|a|d|t|c) keys="$keys$opt" ;;
		*) echo "Usage: sort.sh [-padtc]" >&2; exit 1 ;;
	esac
done
shift $((OPTIND - 1))

if [ -z "$keys" ]; then
	cat
	exit 0
fi

num_keys=${#keys}
sort_args=""
i=1
while [ "$i" -le "$num_keys" ]; do
	sort_args="$sort_args -k$i,$i"
	i=$((i + 1))
done
sort_args="$sort_args -k$((num_keys + 1)),$((num_keys + 1))n"

awk -v keys="$keys" '
function isdate(s) { return s ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/ }

function is_task_prefix(s) {
	return s ~ /^\([A-Z]\)$/ || s ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/
}

function is_numbered() { return $1 ~ /^[0-9]+$/ && NF > 1 && is_task_prefix($2) }

function priority() {
	if ($(1 + offset) ~ /^\([A-Z]\)$/) return substr($(1 + offset), 2, 1)
	return "~"
}

function added_date() {
	if ($(1 + offset) ~ /^\([A-Z]\)$/) {
		if (isdate($(2 + offset))) return $(2 + offset)
	} else if (isdate($(1 + offset))) return $(1 + offset)
	return "9999-99-99"
}

function due_date(    i, s, pos) {
	for (i = 1 + offset; i <= NF; i++) {
		s = $i
		pos = match(s, /DUE:[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]/)
		if (pos > 0) return substr(s, pos + 4, 10)
	}
	return "9999-99-99"
}

function first_tag(    i, s) {
	for (i = 1 + offset; i <= NF; i++) {
		s = $i
		if (match(s, /^\+[^[:space:]]/)) return s
	}
	return "~"
}

function first_context(    i, s) {
	for (i = 1 + offset; i <= NF; i++) {
		s = $i
		if (match(s, /^@[^[:space:]]/)) return s
	}
	return "~"
}

{
	offset = is_numbered() ? 1 : 0
	line_num = offset ? $1 : NR

	out = ""
	n = length(keys)
	for (i = 1; i <= n; i++) {
		k = substr(keys, i, 1)
		if (k == "p") v = priority()
		else if (k == "a") v = added_date()
		else if (k == "d") v = due_date()
		else if (k == "t") v = first_tag()
		else if (k == "c") v = first_context()
		if (i > 1) out = out "\t"
		out = out v
	}
	print out "\t" line_num "\t" $0
}' | LC_ALL=C sort -t "$(printf '\t')" $sort_args | cut -f$((num_keys + 2))-
