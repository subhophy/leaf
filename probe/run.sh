#!/bin/sh
# Checks and times the Predictor alone, on the sample and on stress projects. Scratch branch only.
set -e
D=/tmp/leaf-predict
rm -rf $D && mkdir -p $D && cd $D
git clone -q --branch claude/predict-probe https://github.com/subhophy/leaf.git src
cd src
export SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
swiftc -O -o $D/predict Sources/Leaf/Predictor.swift probe/main.swift
python3 scripts/make-stress-projects.py $D/stress > /dev/null
$D/predict Examples/sample-paper/main.tex $D/stress/paper/main.tex $D/stress/lines-10k/main.tex $D/stress/lines-50k/main.tex $D/stress/long-lines/main.tex
