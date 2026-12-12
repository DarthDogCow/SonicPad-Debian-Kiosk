#!/bin/bash

# Stop if create_rootfs.sh fails, rather than packing a broken rootfs
set -e

if [ "$EUID" -ne 0 ]
  then echo "Please run as root"
  exit
fi

./create_rootfs.sh
./pack_img.sh

echo "Happy hacking"