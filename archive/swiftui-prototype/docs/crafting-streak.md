# Crafting streak

Account offers **Crafting streak**, with the description **Lets you track your
consecutive crafting days!** Choose Off (default), Show on Home, or Show in Notes.
On Home, tapping the count opens Notes. The Notes count is a status. When any
of the last seven days counted, both placements show that week through today.
Each day offers a progress note with its date prefilled. A missed day can be
marked manually, and a manual mark can be undone. Automatic activity takes
precedence if a day has both. A known zero has an outline flame, while loading
and unavailable states use an ellipsis.

The mode is local to this installation and signed-in user, stored under
`crafting-streak-mode.<userID>`. On first use, the retained legacy
`show-crafting-streak.<userID>` boolean migrates true to home and false/missing
to off. Any existing new value wins; invalid values display off. The legacy
key remains untouched for older app versions. No backend preference changes.

The streak reads both owned progress-note collections, PocketBase's
`crafting_activity` slots from the past 400 days, and all owned
`crafting_day_marks`. It reads only the needed fields and rejects incomplete
or inconsistent pagination. An offline or failed read shows unavailable.
The streak is refreshed on return to the surface, foregrounding, reconnection,
and changes to the library. Manual marks are online-only and use the shared
PocketBase create/delete rules.

Saved note dates and manual marks are calendar labels. Activity slots are UTC
instants projected into the account timezone. Distinct days count consecutively
through today or yesterday, and date arithmetic is independent of DST. The day
display updates once a minute. The server decides which operations create
activity, including accepted mobile writes covered by the server hooks.

New notes default to the account's current day. The editor retains a date string,
materializes it in the picker's timezone for display, and extracts the components
in that same timezone after a choice. Submission materializes those saved
components in the transport's device timezone, matching its existing date-only
serialization. Inline note editing also retains a date string and rematerializes the picker
components in its current timezone. Saved and picked labels survive device
timezone changes without moving to the account timezone.

Shared synthetic count cases are in
`OrganizedGlitterTests/Fixtures/crafting-streak-cases.json`. Each case supplies
an ISO UTC instant, IANA timezone, saved note date strings, and expected count.
Native tests load the JSON directly; the web implementation can consume the
same cases. They cover duplicates, gaps, invalid dates, future dates, leap days,
DST boundaries, timezone midnight, and year rollover.
