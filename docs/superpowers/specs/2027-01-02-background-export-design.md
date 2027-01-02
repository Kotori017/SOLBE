# Background export and export scope (Mac)

Approved 2027-01-02. The user wants to keep editing while photos are exported, and to choose which photos are exported.

**Queue**
- Every export is a job in one queue, run one at a time by a second `EditorViewModel` that never renders a preview.
  A job holds the file and the edit as they were when the button was pressed, so later edits are not mixed in.
- A developed-film engine of its own (`MetalSimulationBackend.background`). Between its GPU steps the export waits
  while a preview is rendered or was just rendered, at most a quarter of a second per step so it always gets on.
- The top bar shows progress; clicking it lists the jobs and stops one or all.
- A photo that fails is skipped and named in one message at the end. An existing file is never overwritten by a batch;
  a number is added.
- The export sheet shows the folder of the last export; the icon left of the path opens the Finder dialog. Without a
  folder yet, or when it is gone, the export button opens the dialog first (user request).
- ⌥-clicking Export in the top bar (or ⌥⌘⇧E) exports the selected photos with the last export's settings and folder,
  without the sheet. Whether editing goes on follows the background setting.
- Saving to the Photos app was removed on the Mac (user request);
  adding photos from it stays.

**When editing goes on**
- Auto, Always On, Always Off. Auto needs a good diagnosis and, for the photo at hand, enough free memory. Otherwise
  editing stops while that photo is exported, as it did before.
- The diagnosis runs once in the background after the first launch and can be repeated: a 24 MP sample is exported while
  a preview is dragged. Enough means 15 pictures a second and room for a 24 MP export.
- Always On ignores the diagnosis. While it does so against a bad diagnosis, or while the running export is short of
  memory, an orange gauge in the top bar says that editing may slow down. Otherwise nothing is shown (user request).

**Which photos**
- The open photo, the selected ones, those changed since their last export, all edited ones, or the whole list.
- ⌘-click and ⇧-click select several photos in the list. The open photo is always one of them.
- "Changed since last export" compares a digest of the edit with the one that was exported. An edited photo that was
  never exported counts; an untouched one does not.

Alternatives: exporting with the editor itself (it has to drop its preview and lock), or a helper process (twice the
memory, no shared caches). The iPhone app is unchanged.
