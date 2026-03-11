#!/bin/bash
set -euo pipefail

DB="$HOME/Library/Containers/com.apple.Safari/Data/Library/Safari/SafariTabs.db"
BACKUP="$HOME/Desktop/SafariTabs_backup_$(date +%Y%m%d_%H%M%S).db"

if ! [ -f "$DB" ]; then
    echo "ERROR: Safari tabs database not found at: $DB"
    exit 1
fi

# Check Safari is not running
if pgrep -x Safari > /dev/null 2>&1; then
    echo "ERROR: Safari is running. Please quit Safari first (Cmd+Q)."
    echo "If Safari won't quit, run: pkill -9 -f Safari"
    exit 1
fi

# Check for locked database (background Safari processes)
if ! sqlite3 "$DB" "SELECT 1;" > /dev/null 2>&1; then
    echo "ERROR: Database is locked. Kill remaining Safari processes:"
    echo "  pkill -9 -f Safari"
    exit 1
fi

echo "=== Safari Tab Group Duplicate Cleanup ==="
echo ""

# Show current state
echo "Current state:"
sqlite3 "$DB" "SELECT title, COUNT(*) as copies FROM bookmarks WHERE type=1 AND subtype=0 AND parent=0 AND title != '' GROUP BY title ORDER BY copies DESC;"
TOTAL=$(sqlite3 "$DB" "SELECT COUNT(*) FROM bookmarks;")
echo "Total rows: $TOTAL"

# Check if there are actually duplicates
DUPES=$(sqlite3 "$DB" "
    SELECT COALESCE(SUM(cnt - 1), 0) FROM (
        SELECT title, COUNT(*) as cnt FROM bookmarks
        WHERE type=1 AND subtype=0 AND parent=0 AND title != ''
        GROUP BY title HAVING COUNT(*) > 1
    );")

if [ "$DUPES" -eq 0 ]; then
    echo ""
    echo "No duplicate tab groups found. Nothing to do."
    exit 0
fi

echo ""
echo "Found $DUPES duplicate tab group entries."

# Backup
cp "$DB" "$BACKUP"
echo "Backup saved to: $BACKUP"
echo ""

read -p "Delete all duplicates? (y/N) " -n 1 -r
echo
if [[ ! $REPLY =~ ^[Yy]$ ]]; then
    echo "Aborted."
    exit 0
fi

echo "Cleaning up..."

sqlite3 "$DB" <<'ENDSQL'
-- Build the keep list dynamically:
-- 1. All non-tab-group entries (special nodes, profiles, etc.)
-- 2. Tab groups referenced by open windows
-- 3. For each named tab group, keep the one with the most children (oldest as tiebreaker)

CREATE TEMP TABLE keep_ids(id INTEGER PRIMARY KEY);

-- Keep all special/system bookmarks (not user tab groups at root level)
INSERT OR IGNORE INTO keep_ids
    SELECT id FROM bookmarks
    WHERE NOT (type=1 AND subtype=0 AND parent=0 AND title != '');

-- Keep tab groups actively referenced by windows
INSERT OR IGNORE INTO keep_ids
    SELECT tab_group_id FROM windows_tab_groups
    WHERE tab_group_id IN (SELECT id FROM bookmarks);

INSERT OR IGNORE INTO keep_ids
    SELECT active_tab_group_id FROM windows
    WHERE active_tab_group_id IN (SELECT id FROM bookmarks);

INSERT OR IGNORE INTO keep_ids
    SELECT local_tab_group_id FROM windows
    WHERE local_tab_group_id IN (SELECT id FROM bookmarks);

INSERT OR IGNORE INTO keep_ids
    SELECT private_tab_group_id FROM windows
    WHERE private_tab_group_id IN (SELECT id FROM bookmarks);

-- For each unique tab group name, keep the best one (most children, oldest as tiebreaker)
INSERT OR IGNORE INTO keep_ids
    SELECT id FROM bookmarks b1
    WHERE b1.type=1 AND b1.subtype=0 AND b1.parent=0 AND b1.title != ''
    AND b1.id = (
        SELECT id FROM bookmarks b2
        WHERE b2.type=1 AND b2.subtype=0 AND b2.parent=0
        AND b2.title = b1.title
        ORDER BY b2.num_children DESC, b2.id ASC
        LIMIT 1
    );

-- Find duplicate tab groups to delete
CREATE TEMP TABLE groups_to_delete AS
    SELECT id FROM bookmarks
    WHERE type=1 AND subtype=0 AND parent=0 AND title != ''
    AND id NOT IN (SELECT id FROM keep_ids);

-- Find children and grandchildren of groups being deleted
CREATE TEMP TABLE children_to_delete AS
    SELECT id FROM bookmarks WHERE parent IN (SELECT id FROM groups_to_delete);

CREATE TEMP TABLE grandchildren_to_delete AS
    SELECT id FROM bookmarks WHERE parent IN (SELECT id FROM children_to_delete);

-- Delete bottom-up
DELETE FROM bookmarks WHERE id IN (SELECT id FROM grandchildren_to_delete);
DELETE FROM bookmarks WHERE id IN (SELECT id FROM children_to_delete);
DELETE FROM bookmarks WHERE id IN (SELECT id FROM groups_to_delete);

-- Clean up orphaned settings and window references
DELETE FROM settings WHERE parent NOT IN (SELECT id FROM bookmarks);
DELETE FROM windows_tab_groups WHERE tab_group_id NOT IN (SELECT id FROM bookmarks);

-- Fix num_children counts
UPDATE bookmarks SET num_children = (
    SELECT COUNT(*) FROM bookmarks b2 WHERE b2.parent = bookmarks.id
) WHERE type = 1;

-- Bump DAV generation to signal change to sync engine
UPDATE sync_properties SET value = CAST(CAST(value AS INTEGER) + 1 AS TEXT)
    WHERE key = '_dav_generation';

DROP TABLE keep_ids;
DROP TABLE groups_to_delete;
DROP TABLE children_to_delete;
DROP TABLE grandchildren_to_delete;

VACUUM;
ENDSQL

echo ""
echo "=== Done! ==="
echo ""
echo "After cleanup:"
sqlite3 "$DB" "SELECT title, COUNT(*) as copies FROM bookmarks WHERE type=1 AND subtype=0 AND parent=0 AND title != '' GROUP BY title ORDER BY copies DESC;"
echo "Total rows: $(sqlite3 "$DB" "SELECT COUNT(*) FROM bookmarks;")"
echo ""
echo "Next steps:"
echo "1. Open Safari and verify your tab groups look correct"
echo "2. iCloud should sync the cleanup to your other devices within minutes"
echo "3. If anything looks wrong, restore the backup:"
echo "   cp '$BACKUP' '$DB'"
echo ""
echo "If duplicates return after sync, you need to reset iCloud Safari data:"
echo "  1. Turn OFF Safari in iCloud settings on ALL devices"
echo "  2. Go to System Settings > iCloud > Manage Storage > Safari > Delete Data"
echo "  3. Run this script again"
echo "  4. Turn Safari sync back ON (this Mac first, then other devices one at a time)"
