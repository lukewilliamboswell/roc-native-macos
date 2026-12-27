---
title: Listen to Music, Contacts and To-Do with VoiceOver
area: accessibility
kind: research
size: S
depends_on: []
needs_roc_signals_release: no
touches: [docs/releasing.adoc]
---

The builders and examples were compared with the accessibility tree and the source, and what was wrong there is fixed. Only a person can hear the rest. Follow the steps under "VoiceOver" in [Checks by hand](../../docs/releasing.adoc#voiceover-by-hand), about 15 minutes in three apps. Fix what sounds wrong, and delete this plan.

## Performance

Nothing can grow, because this changes no code. If VoiceOver stalls at a long list, record it with `--observe`, as [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient) says.
