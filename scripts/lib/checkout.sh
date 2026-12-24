# What the owner's yes to a release step is for: the checkout's commit, and its uncommitted changes as
# `git status --porcelain` lists them. Source it; it runs nothing.
# shellcheck shell=bash
#
# A step reads both before it asks and puts the commit on the card. After the yes it calls checkout_is: the wait
# can be ten minutes, and a checkout that moved or changed meanwhile is not what the owner approved. For a tree
# that has changes it compares their list, not their contents.

# checkout_is ROOT COMMIT CHANGES: true when the checkout at ROOT is at COMMIT and its uncommitted changes are exactly
# CHANGES; false when either differs or can't be read.
checkout_is() {
  local head changes
  head=$(git -C "$1" rev-parse HEAD) || return 1
  changes=$(git -C "$1" status --porcelain) || return 1
  [[ $head == "$2" && $changes == "$3" ]]
}
