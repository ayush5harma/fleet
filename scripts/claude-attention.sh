#!/usr/bin/env bash
# claude-attention: Claude Code `Notification` hook that rings the terminal
# BEL through the hook's `terminalSequence` output, so the terminal marks the
# surface a session is waiting in. Registered in claude-settings.base.json for
# the notification types that mean "a human is wanted" (permission_prompt,
# idle_prompt, the elicitation dialogs, agent_needs_input) and for
# agent_completed, the same events Claude Code itself turns into a desktop
# notification -- so this adds a marker to an alert it already decided to
# raise, and never invents one.
#
# WHY A BEL, AND WHY A HOOK (measured on Claude Code 2.1.263, 2026-09-07):
# under Ghostty (the terminal then) the built-in channel
# (preferredNotifChannel = auto resolved to "ghostty") sent OSC 777, a desktop
# notification and nothing else; the iterm2_with_bell channel is the only one
# that also rings. A desktop notification cannot say WHICH window or tab
# wants you; a BEL can, because a terminal marks the one that rang (iTerm2
# and Terminal.app badge and bounce on it, which was not re-measured on
# Terminal.app), so the script is not specific to any terminal. A hook
# cannot write to the tty directly (a hook subprocess has no controlling
# terminal, and stdout is captured as JSON), which is what `terminalSequence`
# exists for: Claude Code emits the sequence on the hook's behalf, and its
# allowlist admits OSC 0/1/2/9/99/777 and BEL only.
#
# In a background session (`claude --bg`) there is no terminal and the
# sequence is dropped and nothing marks those. The
# script reads nothing from the hook input on purpose: the matcher in the
# settings floor already selects the events, and a hook that fails open (exit
# 0, no output) is the right failure mode for a cosmetic signal.
cat >/dev/null
printf '{"terminalSequence":"\\u0007"}\n'
