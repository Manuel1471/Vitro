# Vitro Native Primitives Specification (v1)

This document defines the 7 native UI primitives supported by Vitro, their wire tags, property schemas, property categories, default values, and node lifecycle semantics.

---

## 1. Primitive Registry

Every native node created over the wire protocol carries a 1-byte `primitive_tag`.

| Tag    | Atom Name      | Description                                                |
| ------ | -------------- | ---------------------------------------------------------- |
| `0x01` | `:window`      | Top-level OS window surface and root container             |
| `0x02` | `:view`        | Generic rectangular layout/visual container                |
| `0x03` | `:text`        | Read-only styled text display                              |
| `0x04` | `:text_input`  | Editable single-line or multi-line text field              |
| `0x05` | `:image`       | Raster or decoded image surface                            |
| `0x06` | `:scroll_view` | Scrollable viewport clipping and translating its children  |
| `0x07` | `:canvas`      | Immediate-mode 2D vector/command drawing surface           |

---

## 2. Property Categories

All node properties fall into one of three categories:

1. **`:layout`** — Properties consumed by Vitro's pure-Elixir layout engine (e.g., flexbox/box sizing, scroll content extents, intrinsic bounds) or window geometry constraints. Layout properties influence `SET_FRAME` computations rather than being interpreted solely as paint attributes.
2. **`:visual`** — Properties applied directly by the native renderer when painting or configuring the OS surface/widget (colors, borders, typography, opacity, visibility, drawing commands).
3. **`:event`** — Event-related subscriptions or interaction flags that govern OS input dispatch back to Elixir (e.g., `on_click`, `on_change`, `on_focus`, `on_scroll`, `on_resize`, `on_close`, or behavioral flags that enable/disable interaction).

### Common Value Types

| Type Name   | Elixir Representation                        | Wire Type (`protocol.md`)          |
| ----------- | -------------------------------------------- | ---------------------------------- |
| `boolean`   | `true \| false`                              | `0x01` bool (`0 \| 1`)             |
| `integer`   | `integer()`                                  | `0x02` int64                       |
| `float`     | `float()` (or integer coerced to float)      | `0x03` float64                     |
| `string`    | `String.t()` (UTF-8 binary)                  | `0x04` binary/string               |
| `atom`      | `atom()` (known static enum atom)            | `0x05` atom                        |
| `rgba`      | `{r, g, b, a}` with `0..255` integer channels | `0x06` rgba (`r::8,g::8,b::8,a::8`) |
| `nil`       | `nil` (unsets / uses platform default)       | `0x00` nil                         |
| `binary`    | `binary()` (e.g., encoded canvas commands)   | `0x04` binary/string               |

---

## 3. Primitive Specifications

### 3.1 `0x01` `:window`

Represents a top-level native OS window. A `:window` node is always a root node (`parent_id` does not exist; it cannot be inserted as a child of another node).

#### Properties

| Property           | Category  | Type               | Default              | Notes                                                  |
| ------------------ | --------- | ------------------ | -------------------- | ------------------------------------------------------ |
| `title`            | `:visual` | `string`           | `""`                 | Window title bar text                                  |
| `width`            | `:layout` | `float \| integer` | `800.0`              | Initial/requested content width in logical points      |
| `height`           | `:layout` | `float \| integer` | `600.0`              | Initial/requested content height in logical points     |
| `min_width`        | `:layout` | `float \| nil`     | `nil`                | Minimum resize width constraint (`nil` = unconstrained)|
| `min_height`       | `:layout` | `float \| nil`     | `nil`                | Minimum resize height constraint (`nil` = unconstrained)|
| `resizable`        | `:visual` | `boolean`          | `true`               | Whether user can resize the window                     |
| `visible`          | `:visual` | `boolean`          | `true`               | Controls whether the window is shown                   |
| `background_color` | `:visual` | `rgba \| nil`      | `{255, 255, 255, 255}` | Window surface background fill                       |

- **Events emitted**: `WINDOW_RESIZE` (`0x89`), `WINDOW_CLOSE` (`0x8A`), plus pointer/key events bubbling from descendants if subscribed.

---

### 3.2 `0x02` `:view`

Generic rectangular container used for layout grouping, backgrounds, borders, clipping, and hit-testing.

#### Properties

| Property           | Category  | Type            | Default         | Notes                                                  |
| ------------------ | --------- | --------------- | --------------- | ------------------------------------------------------ |
| `background_color` | `:visual` | `rgba \| nil`   | `nil`           | Fill color (`nil` = transparent / no fill)             |
| `border_color`     | `:visual` | `rgba \| nil`   | `nil`           | Border stroke color (`nil` = no border stroke)         |
| `border_width`     | `:visual` | `float`         | `0.0`           | Border stroke thickness in logical points (`>= 0.0`)   |
| `border_radius`    | `:visual` | `float`         | `0.0`           | Corner radius in logical points (`>= 0.0`)             |
| `opacity`          | `:visual` | `float`         | `1.0`           | Alpha multiplier clamped to `0.0..1.0`                 |
| `clip`             | `:visual` | `boolean`       | `false`         | Clips child rendering to this view's bounds            |
| `visible`          | `:visual` | `boolean`       | `true`          | When `false`, node (and subtree) is not painted        |
| `z_index`          | `:visual` | `integer`       | `0`             | Sibling paint/hit-test stacking order                  |

- **Children**: Allowed (ordered list of child nodes).
- **Events emitted**: `POINTER_DOWN` (`0x81`), `POINTER_UP` (`0x82`), `POINTER_MOVE` (`0x83`), `FOCUS_CHANGED` (`0x87`).

---

### 3.3 `0x03` `:text`

Leaf primitive for displaying styled, optionally selectable text.

#### Properties

| Property      | Category  | Type              | Default         | Notes                                                      |
| ------------- | --------- | ----------------- | --------------- | ---------------------------------------------------------- |
| `content`     | `:layout` | `string`          | `""`            | UTF-8 text string to render; affects intrinsic measurement |
| `font_family` | `:layout` | `string \| nil`   | `nil`           | Font family name (`nil` = OS system UI font)               |
| `font_size`   | `:layout` | `float`           | `14.0`          | Font size in logical points (`> 0.0`)                      |
| `font_weight` | `:layout` | `atom \| integer` | `:normal`       | `:normal`, `:bold`, or numeric weight (`100..900`)         |
| `color`       | `:visual` | `rgba`            | `{0, 0, 0, 255}`| Foreground text color                                      |
| `align`       | `:visual` | `atom`            | `:left`         | Allowed: `[:left, :center, :right]`                        |
| `line_height` | `:layout` | `float \| nil`    | `nil`           | Explicit line height in points (`nil` = font metrics)      |
| `max_lines`   | `:layout` | `integer \| nil`  | `nil`           | Maximum visible lines before truncation (`nil` = unlimited)|
| `selectable`  | `:event`  | `boolean`         | `false`         | Enables user text selection and copy interaction           |

- **Children**: Not permitted (leaf node).

---

### 3.4 `0x04` `:text_input`

Interactive text entry primitive supporting single-line, multi-line, and secure/password modes.

#### Properties

| Property            | Category  | Type             | Default               | Notes                                                 |
| ------------------- | --------- | ---------------- | --------------------- | ----------------------------------------------------- |
| `value`             | `:visual` | `string`         | `""`                  | Current text value (controlled from Elixir)           |
| `placeholder`       | `:visual` | `string`         | `""`                  | Hint string displayed when `value == ""`              |
| `font_family`       | `:layout` | `string \| nil`  | `nil`                 | Font family name (`nil` = OS system UI font)          |
| `font_size`         | `:layout` | `float`          | `14.0`                | Font size in logical points (`> 0.0`)                 |
| `color`             | `:visual` | `rgba`           | `{0, 0, 0, 255}`      | Input text color                                      |
| `placeholder_color` | `:visual` | `rgba`           | `{140, 140, 140, 255}`| Placeholder text color                                |
| `multiline`         | `:layout` | `boolean`        | `false`               | `false` = single-line field; `true` = multi-line area |
| `secure`            | `:visual` | `boolean`        | `false`               | Masks characters for password entry                   |
| `disabled`          | `:event`  | `boolean`        | `false`               | Disables editing and focus acquisition                |
| `max_length`        | `:event`  | `integer \| nil` | `nil`                 | Maximum UTF-8 character/codepoint limit (`nil` = none)|

- **Children**: Not permitted (leaf node).
- **Events emitted**: `TEXT_CHANGED` (`0x86`), `FOCUS_CHANGED` (`0x87`), `KEY_DOWN` (`0x84`), `KEY_UP` (`0x85`).

---

### 3.5 `0x05` `:image`

Displays a raster image loaded from a source path, URI, or inline encoded bytes.

#### Properties

| Property        | Category  | Type     | Default     | Notes                                                           |
| --------------- | --------- | -------- | ----------- | --------------------------------------------------------------- |
| `source`        | `:visual` | `string \| nil` | `nil` | File path, asset identifier, or image URI                       |
| `fit`           | `:visual` | `atom`   | `:contain`  | Allowed: `[:contain, :cover, :fill, :none]`                     |
| `opacity`       | `:visual` | `float`  | `1.0`       | Alpha multiplier clamped to `0.0..1.0`                          |
| `border_radius` | `:visual` | `float`  | `0.0`       | Rounded corner clip radius in logical points (`>= 0.0`)         |

- **`fit` Modes**:
  - `:contain` — Scale uniformly so entire image fits inside frame (preserving aspect ratio).
  - `:cover` — Scale uniformly to completely cover frame, clipping overflow.
  - `:fill` — Stretch non-uniformly to fill exact frame width and height.
  - `:none` — Render at intrinsic pixel/point size without scaling.
- **Children**: Not permitted (leaf node).

---

### 3.6 `0x06` `:scroll_view`

Clipped viewport container that supports vertical, horizontal, or bi-directional scrolling over a content area.

#### Properties

| Property          | Category  | Type      | Default     | Notes                                                    |
| ----------------- | --------- | --------- | ----------- | -------------------------------------------------------- |
| `direction`       | `:layout` | `atom`    | `:vertical` | Allowed: `[:vertical, :horizontal, :both]`               |
| `scroll_x`        | `:visual` | `float`   | `0.0`       | Horizontal scroll offset in logical points (`>= 0.0`)    |
| `scroll_y`        | `:visual` | `float`   | `0.0`       | Vertical scroll offset in logical points (`>= 0.0`)      |
| `content_width`   | `:layout` | `float`   | `0.0`       | Total scrollable content width in logical points         |
| `content_height`  | `:layout` | `float`   | `0.0`       | Total scrollable content height in logical points        |
| `show_scrollbars` | `:visual` | `boolean` | `true`      | Whether native scrollbars are visible                    |

- **Children**: Allowed (children positioned within the scrollable content coordinate space).
- **Events emitted**: `SCROLL` (`0x88`).

---

### 3.7 `0x07` `:canvas`

2D immediate-mode drawing surface driven by serialized draw command lists.

#### Properties

| Property    | Category  | Type                | Default | Notes                                                  |
| ----------- | --------- | ------------------- | ------- | ------------------------------------------------------ |
| `commands`  | `:visual` | `binary \| nil`     | `nil`   | Packed binary draw command buffer for the native 2D backend |
| `antialias` | `:visual` | `boolean`           | `true`  | Enables anti-aliased path/shape rasterization          |

- **Children**: Not permitted (leaf node).
- **Events emitted**: `POINTER_DOWN` (`0x81`), `POINTER_UP` (`0x82`), `POINTER_MOVE` (`0x83`).

---

## 4. Node Lifecycle

Every native node transitions through a deterministic lifecycle driven by Elixir mutation batches:

1. **Allocation (`CREATE_NODE`)**:
   - Elixir assigns a unique unsigned 32-bit `node_id` (`1..0xFFFFFFFF`; `0` is reserved as invalid/null).
   - Native backend allocates the platform backing structure for `primitive_tag` initialized with default properties.
   - Node is initially detached (not mounted in any parent's child list) and has zero frame `{0.0, 0.0, 0.0, 0.0}` until `SET_FRAME` / `INSERT_CHILD`.

2. **Configuration & Layout (`UPDATE_PROPS`, `SET_FRAME`)**:
   - `UPDATE_PROPS` updates only the changed property keys (diffed in Elixir). Unspecified properties retain their current or default values.
   - `SET_FRAME` sets the layout-computed bounding box `{x, y, width, height}` in parent-relative logical points.

3. **Tree Attachment (`INSERT_CHILD`, `REMOVE_NODE`)**:
   - `INSERT_CHILD` inserts `child_id` into `parent_id` at 0-based `index`.
   - `REMOVE_NODE` detaches `child_id` from `parent_id` **without destroying** `child_id` (allowing node reparenting or pooling within the same batch or subsequent batches).

4. **Atomic Commit (`COMMIT_BATCH`)**:
   - Native backend stages mutations within a frame batch and applies visual/tree updates atomically upon `COMMIT_BATCH` (e.g., triggering a single synchronized repaint/display pass).

5. **Deallocation (`DESTROY_NODE`)**:
   - Detaches `node_id` if still attached, releases native resources and event callbacks, and invalidates `node_id`.
   - Destroying a parent node must either be preceded by child `DESTROY_NODE` ops or cleanly release orphaned native resources without leaking memory or firing post-destroy events.
