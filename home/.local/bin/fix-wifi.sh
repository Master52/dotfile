#!/bin/bash

set -u

nmcli radio wifi off || true
sleep 1

sudo modprobe -r rtw88_8822be rtw88_8822b rtw88_pci rtw88_core || true
sleep 1
sudo modprobe rtw88_8822be

nmcli radio wifi on
