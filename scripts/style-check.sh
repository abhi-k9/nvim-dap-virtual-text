#!/usr/bin/env bash

# Run from the repository root so Luacheck picks up .luacheckrc and includes the headless tests.
luacheck `find -name  "*.lua"` --codes
