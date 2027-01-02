# Stills (Mac)

Approved 2027-01-02, with changes by the user: lenses, grain, halation and sharpness are applied too, and what is applied can be
switched.

- The left panel has two tabs, Photos and Gallery. The gallery lists the saved stills as the same cards as the films
  (user request): the brand, the still's name and the film over the film's curves, with the film's colour on the left. The
  four colours are at the top right, and an orange frame marks the still whose settings the photo has.
- A still stores the whole edit. Applying copies only the chosen groups; the rest stays as it is on the photo.
  On at first: film, paper and scanner; color and gamma; lens; grain and film format; halation, diffusion and
  glare; sharpness and noise. Off: white balance, exposure and levels. The focus point, frame shape and RAW decoder are never applied.
- The groups are one setting of the whole gallery, behind the gear button. They are not asked for when applying.
- A group that is left alone but still at its default follows the new film or scanner, as it does when one is picked by
  hand. Without this a photo would keep the halation of the film it had before.
- The four colours show how the still renders the same blue, red, yellow and green at normal exposure.
- Click applies (one undo step). ⌥⌘G or the button saves. The context menu renames, replaces and deletes.
- One JSON file per still in `Stills`. A file that cannot be read is skipped and kept.
- Copy and paste of settings is unchanged. The iPhone app is unchanged.
