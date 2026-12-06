# Media gallery (formerly Photo galleries): moderation and privacy guide (Phase 7)

Albums and photo review are under **Admin → Media gallery** (`/admin/gallery`; the addresses didn't change with the rename). Media gallery moderators (`gallery.moderate`) manage albums, review photos, and add videos; event coordinators (`events.manage`) can create albums for events but can't approve photos.

## Albums

- **Audience:** approved members, or one group's active members. **Albums are never public.**
- **Status:** draft (moderators only), published, archived.
- **Uploads open:** whether members who can see the album may add photos.
- **Event link** (optional): shown only to people who can see that event.
- **Cover:** any approved photo; otherwise the first approved photo.

## Album cover images

Each album's editor (Administration → Media gallery → an album, or the **New album** form) has a **Collection cover image** section:

- **Upload image** / **Replace**: JPEG, PNG, WebP, or HEIC up to the gallery's per-photo limit (Media settings). The file goes straight to restricted storage, then the server re-encodes it (orientation applied, sRGB, all location and camera metadata removed) into the private `media` bucket under `album-covers/<album>/`. The editor confirms that no one under 18 can be identified; a photo of children goes through the album's normal review and photo consent instead, and a moderator can then choose it as the cover.
- **Crop**: drag, pinch, scroll, the slider, or the keyboard, in the same 4:3 frame members see on album cards and the album page. **Adjust crop** repositions a saved cover. Cancelling the file picker or the cropper, **Discard**, or **Cancel upload** never changes the saved cover; nothing changes until **Save cover**.
- **Choose from this album** (gallery moderators): a published photo, with its own crop. The photo stays in the album.
- **Remove**: back to the automatic cover. Only an uploaded cover's own files are deleted; photos, videos, and library files are never touched.

A cover is album metadata, not a gallery item: it never appears in the album and never changes photo or video counts. Members load it only while they can see the album (published, approved members or the album's group), so changing the audience changes who can see the cover at once. Without a chosen cover, cards show the first published photo, then (for video-only albums) the first YouTube/Vimeo video's still, then the gallery placeholder. Gallery moderators can change any album's cover; event coordinators can change covers of albums they created.

## Videos in albums

Gallery moderators add videos under **Add a video** on the album's admin page: a ready library video (YouTube, Vimeo, or uploaded MP4) or a pasted YouTube/Vimeo link (the existing library record is reused). The video is published in the album at once. Members see videos with a Play button and **All / Photos / Videos** filters, and can **Report or ask to remove** under each one. Members can't add videos; their photo uploads are unchanged. See [videos-guide.md](videos-guide.md).

## Member uploads

1. The member chooses photos (JPEG, PNG, WebP, or iPhone HEIC; default limits: 20 MB each, 20 per batch, 60 per day) and adds an optional caption and description. Nothing has to be confirmed.
2. Each original goes straight from the device to the private **quarantine** bucket (`media-uploads`), with progress, cancel, and retry (retrying never duplicates).
3. The server decodes it (HEIC included), applies orientation, converts to sRGB, **removes all metadata including GPS location**, re-encodes the published copies into the album's location in the private `media` bucket, and **deletes the original**. Identical photos in the same album are refused.
4. The photo appears in the album at once for everyone who can see the album. There is no review queue.

## Moderation

Moderators manage published photos on `/admin/gallery/<album>`:

- **Hide** (with an optional note for the uploader), **unhide**, or **remove** (deletes its files).
- Reorder photos and choose the album cover.
- Photos uploaded before photos started publishing on upload may still be listed under **Waiting for review**; approve or reject them there.

## Reports and removal requests

Any viewer can open a photo and choose **Report or ask to remove** (I'm in this photo and want it removed; private information; a child without permission; inappropriate; something else). Reports go to `/admin/gallery/reports`. Moderators can hide the photo while they look, then resolve the report. Honor removal requests from people in a photo promptly.

## Privacy notes to share with members

- Photos are visible only to signed-in approved members (or the album's group), through links that expire after 5 minutes.
- **Anyone who can see a photo can still screenshot or photograph it.** The app can't prevent that.
- Photos are never reused automatically in banners, the home page, or public pages.
- Uploaders can remove their own photos at any time; the files are deleted at once.

## Retention

Rejected, failed, and removed photos' files are deleted when the action happens. No other automatic deletion runs; adopt a written retention policy before adding any.
