# My Look in LunaPods Studio

For future training, [Luna Ultra colour sharing](https://onlinemanual.insta360.com/lunaultra/zh-cn/camera/use/colorgrading) pairs a shot with a QR recipe. For an opt-in collection, record creator permission, camera mode, the original SD file, the recipe and any subsequent edit. Keep observed metadata separate from inferred visual traits. [PPR10K](https://github.com/csjliang/PPR10K) provides portrait RAWs, masks and three expert Camera Raw XMP adjustment sets. [FiveK](https://data.csail.mit.edu/graphics/fivek/) provides multiple renditions of the same scene. [GAICD](https://arxiv.org/abs/1904.04441) measures preferences among crops of the same image. Evaluate on new photographers and scenes before personalizing with the user's own comparisons.

Version 0.8.18 implements the live-view portion of this design. Three scene choices and three framings each have a separate saved look. Local colour changes appear in the moving viewfinder. Capture Frame writes an ungraded source frame and its edited copy to Photos. The [test notes and real-media comparisons](../testing/0.8.18/README.md) describe the supported controls, automatic classification and timing measurements.

Design brief for a personal, editable photo filter. The user keeps the original and can export any version as a separate photo. The filter learns how this person likes photos finished. Suggestions for camera settings or physical framing belong to the capture assistant.

## What is the photo about?

Classify by what the photographer wants to keep in the picture. The same frame of a friend in front of a station could belong to any of the three categories below. Someone crossing a landscape need not turn it into a portrait. When the intention matters and is ambiguous, offer a visual choice between emphasis on the person and emphasis on the place. Accept a spoken correction. Leave uncertain preferences unset.

| Category | Useful subdivisions | Example preference to learn |
| --- | --- | --- |
| Portrait | Face or detail, half-length, full-length or group | In close-ups, preserve skin texture and soften the background a little. In a group portrait, keep the other faces clear. |
| Landscape | A wide view, layers within a scene, an isolated detail | Keep daylight scenes subdued, keep the warmth of sunset, or preserve texture in stone. |
| People & Place | The person leads and the place is recognisable, both matter equally, or a small figure gives the view scale | Lift the person slightly in a half-length street portrait. In a wide landmark shot, keep the architecture legible and the person small. |

Record shot size independently from category. A close-up and a wide view can both show a landscape. A full-length picture can still be about the person. For the first prototype, use three broad scales, close, medium and wide. Let group size, backlight and mixed lighting describe the conditions. The model should only specialise a preference when a user has made relevant choices. These are proposed product categories, not a claim about the distribution of photographic tastes.

## What the filter learns

- **Whole image.** Colour temperature, contrast and colour intensity.
- **Person.** Subject brightness and the preferred handling of skin tone and texture. Preserve the selected person's identity across revisions.
- **Environment.** Background brightness, colour intensity and blur. Keep enough detail in an explicitly protected landmark or another person. Fall back to global controls or the unchanged original if the requested regions cannot be separated reliably.
- **Framing.** Use the existing framing as context. Changing the camera's zoom, moving the gimbal and cropping the picture each require their own intent. A preference for warm portraits should carry no implied change of framing.

Use small comparisons to initialise the filter. Show two versions of the **same real photo** with the same crop and subject. Vary a single visible property, such as background blur. Randomise the side and include “No preference” and “Skip”. Start in the category the user actually shoots. Three comparisons are a proposed onboarding budget. The answers establish a tentative starting point for the dimensions shown. A later comparison on another photo can check whether it transfers. A paper from CVPR 2026 studied same-scene comparisons with 767 participants. Its evidence supports the comparison method. The ideal number of questions for LunaPods remains open. [Kim, Yoo and Kim, CVPR 2026](https://hello-jinwoo.github.io/pps/)

“This one only” applies to the current version. “Remember this for wide travel shots” explicitly updates that part of My Look. If a user independently keeps making similar edits on different photos, offer to remember the pattern. Count repeated revisions to one photo once. Exporting an image or abandoning a session alone is ambiguous. Let the user review or forget a preference. Resolve conflicts in this order: the current instruction, a preference for this type of shot, then a broader preference if the user has given one. An unobserved preference starts neutral. The same photographer can have several legitimate edits in mind for a single image. [Saeedi et al., AISTATS 2018](https://proceedings.mlr.press/v84/saeedi18a.html)

## What gets saved

Keep a reference to the untouched original, the selected subject or region masks, the actual parameters used and their order for each saved version. Render previews from the source and the selected version. A later change to My Look only affects future suggestions. An existing photo can explicitly preview the newer look and save it as another version. “Undo” goes back one edit. “Compare original” always shows the source. A preview JPEG and the camera's SD original are distinct assets. Identify the source and map subject masks to its orientation and crop before full-resolution export.

## Beginner tasks behind the design

| What the photographer wants | At capture | In post |
| --- | --- | --- |
| Keep a friend's face and the view through the window | Check highlights and subject exposure. Suggest a small change of position if the contrast exceeds what the camera can capture. | Lift the person while protecting the view. Offer the amount as a personal choice. [Original photographer's question](https://photo.stackexchange.com/questions/38120/how-do-i-take-a-photo-of-people-before-a-bright-window) |
| Keep the sky and foreground in a landscape | Check whether bright sky detail is still present. | Adjust sky and foreground separately within the recorded range. [Original photographer's question](https://photo.stackexchange.com/questions/26303/why-is-the-sky-in-photos-always-too-white) |
| Keep a friend's face natural under warm indoor lighting | Check for competing light sources on the face. | Adjust the person's colour separately and preserve the atmosphere of the room. [Mixed-light example](https://photo.stackexchange.com/questions/8577/how-to-white-balance-photos-shot-in-mixed-lighting-environments) |
| Know how much of a friend and a landmark to show | Compare two framings while both are still possible. | Keep or soften background detail according to the selected emphasis. [Travel photo and photographer's questions](https://photo.stackexchange.com/questions/50374/how-can-i-improve-this-picture-of-my-friend-on-vacation) |

These are real questions from public photography communities. They establish that these problems occur. Their frequency among LunaPods users and the suggested category boundaries need user testing.

## First evaluation

Have each participant judge two unseen photos per category they have rated. Randomise the presentation of the neutral edit and the personalised edit. Include “Neither” and a tie. Collect the choices by person, category and shot size, along with the number of adjustments before they would keep the photo. Include one deliberate exception and check that the next photo still gets the earlier default. Verify a saved version reopens with the same settings after the profile changes, undo restores just one step, and the original file's digest stays the same.

In 0.8.17 the app already supports saved colour recipes and selective portrait adjustments. The current portrait undo can restore the input for the entire portrait edit sequence. The category profiles, per-edit portrait history and user study above describe proposed work.


## Build 47 routing and personal looks

- Explicit reversible brightness and contrast run in My Look on iPhone. When the user enables online style directions and the workstation enables remote creative planning, Codex can interpret the words as a brief. DeepSeek is the second text provider when configured. The paired local vision model gets the current JPEG and checks the subject, scene and executable controls. The remote providers receive only the current words and language. Tracking, clarifications, follow-ups and local-only requests stay on the local path. iPhone verifies preview or camera changes before reporting them.
- The app records one local training example after Photos successfully saves both its preview frame and visibly edited copy. It deduplicates using the source digest and groups by detected scene, shot size and the luma range of the source. Inside each group it clusters applied brightness, contrast, warmth, saturation and fade. The median recipe of each cluster with at least three distinct originals becomes an optional learned look. Local masks and blur belong to the particular shot and are excluded from the reusable recipe.
- Examples include LunaPods pairs saved on this device after the update. The app requests Photos add-only access, so arbitrary pairs from the existing camera roll are outside this path. Conditions beyond the existing subject/scene taxonomy and brightness ranges still need validated labels or a better classifier.
- Keep the delivery artifact behind both the iOS compile and the still and moving preview checks. Inspect failures by Swift assertion line. Verify with a signed-in paired workstation and a real phone before calling latency or mask quality measured end to end.
