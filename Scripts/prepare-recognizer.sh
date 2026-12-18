#!/bin/sh
set -eu

# Pin the same 0.4.1 sources as before. Keep SwiftPM's shared checkout untouched.
revision=9ad3ebae2fe2b86f0195d6b9f684469f05bb6ce1
mkdir -p .vendor
work=$(mktemp -d .vendor/prepare.XXXXXX)
trap 'rm -rf "$work"' EXIT
repo=.vendor/upstream
if ! git -C "$repo" cat-file -e "$revision^{commit}" 2>/dev/null; then
    git clone --quiet --bare --depth 1 --branch 0.4.1 https://github.com/mattt/AnySpeechRecognizer.git "$work/upstream"
    git -C "$work/upstream" cat-file -e "$revision^{commit}"
    mv "$work/upstream" "$repo"
fi
git -C "$repo" archive -o "$PWD/$work/source.tar" "$revision"
mkdir "$work/AnySpeechRecognizer"
tar -xf "$work/source.tar" -C "$work/AnySpeechRecognizer"
git apply --directory="$work/AnySpeechRecognizer" Patches/Parakeet.patch
cp Patches/VocabularyBoost.swift "$work/AnySpeechRecognizer/Sources/AnySpeechRecognizer/Parakeet/"
touch "$work/AnySpeechRecognizer/.prepared"
if [ -d .vendor/AnySpeechRecognizer ]; then
    mv .vendor/AnySpeechRecognizer "$work/previous"
fi
mv "$work/AnySpeechRecognizer" .vendor/AnySpeechRecognizer
