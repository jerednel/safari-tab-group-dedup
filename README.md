# Safari Tab Group Deduplicator

Fixes a Safari/iCloud sync bug where tab groups duplicate exponentially, creating tens of thousands of entries in `SafariTabs.db`. This makes Safari unusable — especially on iPhones synced via iCloud.

## The Bug

Safari stores tab groups in `~/Library/Containers/com.apple.Safari/Data/Library/Safari/SafariTabs.db`. A CloudKit sync loop can cause tab groups to duplicate endlessly. In one case, 3 tab groups became 38,000+ copies with 131,000+ database rows.

## Usage

```bash
# 1. Quit Safari (Cmd+Q)
# 2. If the database is locked, kill background processes:
pkill -9 -f Safari

# 3. Run the script:
bash fix_safari_tabs.sh
```

The script will:
- Show current duplicate counts
- Back up the database to your Desktop
- Ask for confirmation before deleting
- Keep one copy of each tab group (preferring the one with the most tabs, or the one actively open in a window)
- Clean up orphaned children and fix counts
- Bump the sync generation so iCloud picks up the change

## If Duplicates Return After Sync

The iCloud CloudKit data itself may be corrupted. To fix:

1. **Disable Safari sync** on all devices (System Settings → iCloud → Safari)
2. **Delete server-side data**: System Settings → [your name] → iCloud → Manage Storage → Safari → Delete Data
3. **Run this script** again on one Mac
4. **Re-enable Safari sync** on that Mac first, wait a few minutes
5. Re-enable sync on other devices one at a time

## How It Works

Safari's `SafariTabs.db` has a `bookmarks` table with a hierarchy:
- **Root** (id=0) contains tab groups
- **Tab groups** (type=1, subtype=0) contain tabs and a `TopScopedBookmarkList`
- **TopScopedBookmarkList** (type=1, subtype=1) holds tab group start page favorites
- **Tabs/favorites** (type=0) are leaf nodes

The script identifies duplicates by name, keeps the best copy of each, and deletes the rest along with their children.

## Requirements

- macOS with Safari
- `sqlite3` (included with macOS)
