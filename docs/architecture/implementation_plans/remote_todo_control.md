# Implementation Plan: Remote `todo` Control

> **Global Architecture:** This plan implements [`../ha_entity_control_design.md`](../ha_entity_control_design.md) for `todo` (shopping / task list) entities. It builds on the existing `TodoCard` and `TodoDetailsPopup` in `lib/widgets/todo_widget.dart` and reuses the generic `ha_action` / `ha.action_result` relay from [`remote_media_player_control.md`](remote_media_player_control.md).

---

## 1. `todo` Capability Set

`widget_sync.py` translates `TodoListEntityFeature` (`supported_features`) into normalized `capabilities` on every synced `todo.*` entity:

| HA `TodoListEntityFeature` | Normalized Capability | UI Surface |
| :--- | :--- | :--- |
| `UPDATE_TODO_ITEM` | `toggle_item` | Popup tap on an open or completed item row toggles its checkbox (`completed` ↔ `needs_action`) |

*(Intentionally omitted on the 170×320 screen: `CREATE_TODO_ITEM`, `DELETE_TODO_ITEM`, `SET_DUE_DATE_ON_ITEM`, `SET_DUE_DATETIME_ON_ITEM`, `SET_DESCRIPTION_ON_ITEM`, and `MOVE_TODO_ITEM`. Adding or renaming free-form text requires a keyboard, and deleting items permanently from a tiny list risks accidental data loss.)*

---

## 2. Layer-by-Layer Changes

### 2.1 Home Assistant Integration (`integrations/home_assistant/`)

1. **Translate `supported_features` → `capabilities` & include item `uid` (`widget_sync.py`):**
   - Emit `capabilities: ["toggle_item"]` when `TodoListEntityFeature.UPDATE_TODO_ITEM` is set (empty list for read-only lists).
   - Update `_compact_todo_items` to preserve each item's `uid` (string, ≤ 64 chars) when Home Assistant returns it alongside `summary`, `done`, and `due`. Using `uid` avoids ambiguity when two items have the same summary; fall back to `summary` only if an integration omits `uid`.
2. **Service allowlist & immediate list refresh (`__init__.py`, `widget_sync.py`):**
   - Allow `domain == "todo"` with `service == "update_item"` only.
   - Allowlist `data` keys: `item` (non-empty string, `uid` or `summary` of an item currently in the list) and `status` in `{"completed", "needs_action"}`. Reject `rename`, `due_date`, `due_datetime`, and `description`.
   - After `todo.update_item` succeeds, immediately call `_async_refresh_and_push_lists((entity_id,))` so the updated `items` array reaches the MixPad right away—even if an integration delays or coalesces the count state change.

### 2.2 Go Daemons (`src/go/mixpad/`)

- Reuses the generic `ha_action` relay with no daemon changes (`todo` is already in `colourcat` and `const.py`).

### 2.3 Flutter UI (`src/ui/mixpad_flutter_gui/`)

1. **Model update (`lib/widgets/todo_widget.dart`):**
   - Add optional `final String uid;` field to `TodoItem`, parsed from `item['uid']` in `todoItems(...)`.
   - Action target identifier: `item.uid.isNotEmpty ? item.uid : item.summary`.
2. **Interactive `TodoDetailsPopup` (`lib/widgets/todo_widget.dart`):**
   - Card tap continues to open `TodoDetailsPopup` (never check off items directly on the card, where accidental touches during swipes would silently complete tasks).
   - When `capabilities.contains('toggle_item')`:
     - Each row on the **To do** page renders a clear touchable checkbox (`Icons.check_box_outline_blank`) and responds to `GestureDetector(onTap: ...)` by dispatching `UiIpcService.instance.sendHaAction(ent.entityId, 'todo', 'update_item', {'item': id, 'status': 'completed'})`.
     - Each row on the **Done** page renders a checked box (`Icons.check_box`) and tapping it re-opens the item (`status: 'needs_action'`), giving immediate undo for a mis-tap.
     - While an item's `req_id` is in flight, show a subtle pending highlight on that row (no continuous spinner animation) and ignore duplicate taps on the same item until the updated list or `ha.action_result` arrives.
     - Pagination: for lists with > 5 open items (up to the 20 synced items), paginate the **To do** items across `PageView` pages (`To do 1/2`, `To do 2/2`, `Done`) instead of truncating at `+N more`, keeping every page non-scrolling and swipeable within 170×320.
   - If `capabilities` is empty, keep the existing read-only `TodoDetailsPopup` unchanged.
3. **Localisation (`src/i18n/en.json`, `fr.json`):**
   - Add keys for `todo.tap_to_complete` / `todo.tap_to_reopen` (if hint needed) and pagination header labels.

---

## 3. Verification

- **Python (`scripts/test.sh ha`):** Unit tests verifying `TodoListEntityFeature.UPDATE_TODO_ITEM` → `toggle_item`, `uid` preservation in `_compact_todo_items`, `todo.update_item` rejecting disallowed fields (`rename`/`description`), allowlist enforcement, and immediate post-action `_async_refresh_todo_items` push.
- **Flutter (`scripts/test.sh flutter`):** Widget tests in `test/todo_widget_test.dart` covering completing an open item, re-opening a done item (undo), in-flight double-tap suppression, multi-page pagination, and read-only fallback when `capabilities` is empty.
