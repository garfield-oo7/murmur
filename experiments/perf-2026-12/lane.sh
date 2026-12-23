#!/bin/zsh
# lane.sh RECOGNIZER VARIANT...   caches one recognizer over several audio variants
cd "$(dirname "$0")"; rec=$1; shift
python3 fetch.py ${@/#/$rec@}
