#!/bin/sh
sed -n 's/^pass=//p' "$(dirname "$0")/vps.config" | tr -d '\r\n'
