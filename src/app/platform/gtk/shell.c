// The GTK 4 half of fabrum's GTK platform: one window whose content is an
// overlay of fabrum's base canvas (a GtkDrawingArea drawn by the app's
// renderer) and a GtkFixed host holding GTK's own widgets and more canvas
// layers, placed at the frames fabrum lays out; scrolled windows whose
// documents hold canvases and widgets of their own; the application's
// menu bar, alert and file dialogs, popover menus, the clipboard, frame
// requests, focus routing, the theme, and the in-process automation
// debug scripts use.
//
// Everything is driven from Zig: `gtk.zig` reconciles, and this file only
// makes, changes and arranges GTK objects, and reports what the user did
// through `fabrum_gtk_host`. A port of `appkit/shell.m`.
#include <gtk/gtk.h>
#include <inttypes.h>
#include <stdatomic.h>
#include <stdint.h>
#include <string.h>

// The caret of a drawn text input, in points from the top left of canvas
// layer `layer`, and which text it edits: `generation` changes when the
// text changes under an input method session.
typedef struct {
    unsigned layer;
    double x, y, height;
    uint64_t target, generation;
} fabrum_gtk_caret;

typedef struct {
    void *ctx;
    // Runs a frame for content of `width` by `height` points.
    void (*frame)(void *ctx, double width, double height);
    // Draws canvas layer `layer` into `cr`, whose origin is its top left.
    void (*draw_layer)(void *ctx, unsigned layer, cairo_t *cr, double width, double height);
    // Whether canvas layer `layer` takes pointer input at (x, y), in points
    // from its top left.
    bool (*hit_layer)(void *ctx, unsigned layer, double x, double y);
    // The pointer, in points from the top left of canvas layer `layer`, or
    // of the content if `layer` is -1. Bit 0 of `buttons` is the primary
    // button. Returns scroll consumption for wheel deltas, pointer ownership otherwise.
    bool (*mouse)(void *ctx, int layer, double x, double y, unsigned buttons, double scroll_x, double scroll_y);
    // Native container `id` scrolled: what it shows starts at (x, y) of its
    // content.
    void (*scroll)(void *ctx, uint64_t id, double x, double y);
    // Tab (forward nonzero) or Shift-Tab, from wherever focus is.
    void (*tab)(void *ctx, int forward);
    // Space or Return while the canvas has focus.
    void (*activate)(void *ctx);
    bool (*enter)(void *ctx);
    // A key pressed (`phase` 0), repeated (1) or released (2) while drawn
    // content has focus, and not taken by an input method. `keyval` is
    // GDK's, `lower` the character the key types unshifted (0 if none),
    // and `text` what it types now, if anything. Returns whether it was taken.
    bool (*key)(void *ctx, unsigned keyval, unsigned lower, unsigned keycode, int phase, unsigned modifiers, const char *text, size_t len);
    // Text from the input method for the focused drawn text input: `kind` 0
    // is a commit and 1 a pre-edit, whose cursor is the byte range from
    // `cursor_start` to `cursor_end`, or -1 for none.
    bool (*text)(void *ctx, int kind, const char *text, size_t len, int cursor_start, int cursor_end);
    // Where the focused drawn text input's caret is, if one is: false if not.
    bool (*input_caret)(void *ctx, fabrum_gtk_caret *caret);
    // What the user did to native element `id`; see `EventKind` in gtk.zig.
    void (*event)(void *ctx, uint64_t id, int kind, double number, const char *text, size_t len);
    // Whether the window may close (`quit` 0) or the app quit (1) now.
    bool (*should_close)(void *ctx, int quit);
    void (*will_terminate)(void *ctx);
    // Assistive technology asked for the accessibility tree (`enabled` 1).
    void (*ax_state)(void *ctx, int enabled);
    // Assistive technology did `action` (an `ActionKind`) to node `id`.
    bool (*ax_action)(void *ctx, uint64_t id, int action, double argument);
} fabrum_gtk_host;

// Called with text, or NULL for none, valid for the call.
typedef void (*fabrum_gtk_text_callback)(void *ctx, const char *text, size_t len);
// Called with the index of the button or item chosen, or -1 for none.
typedef void (*fabrum_gtk_index_callback)(void *ctx, long index);

typedef struct {
    const char *title;
    double width;
    double height;
    double min_width;
    double min_height;
    int dark;
    int visible, borderless, transparent, passthrough, shadowless;
} fabrum_gtk_options;

// One stop in a stacking order, bottom to top.
typedef struct {
    // The canvas layer's index, or -1 for a native widget.
    int canvas;
    void *widget;
} fabrum_gtk_slot;

typedef struct {
    double accent[4], text[4], secondary_text[4], window_background[4], control_background[4], separator[4], focus_ring[4];
    double font_size;
    double control_height;
    int full_keyboard_access;
    int dark;
} fabrum_gtk_theme_values;

// One item of a popup menu, as `app.platform.MenuItem` flattened.
typedef struct {
    const char *title;
    size_t title_len;
    int kind; // 0 item, 1 header, 2 separator, 3 submenu
    long id;
    bool enabled;
    unsigned depth;
} fabrum_gtk_menu_item;

// Kinds of native object, as in gtk.zig's `Kind`.
enum {
    KIND_BUTTON,
    KIND_CHECKBOX,
    KIND_SWITCH,
    KIND_SLIDER,
    KIND_TEXT_FIELD,
    KIND_PROGRESS,
    KIND_MENU_ITEM,
    KIND_ALERT,
    KIND_SCROLL_VIEW,
    KIND_TEXT_AREA,
    KIND_SEARCH_FIELD,
    KIND_SECURE_FIELD,
    KIND_SPINNER,
    KIND_DROPDOWN,
    KIND_RADIO_GROUP,
    KIND_STEPPER,
    KIND_LABEL,
};

// Kinds of event, as in gtk.zig's `EventKind`.
enum {
    EVENT_ACTIVATE,
    EVENT_TOGGLE,
    EVENT_NUMBER,
    EVENT_TEXT,
    EVENT_SUBMIT,
    EVENT_FOCUS,
    EVENT_COMPOSITION_END,
    EVENT_RESPONSE,
    EVENT_SELECT,
};

// A native object: a widget of the host or of a document, a menu item, or
// an alert. Handles are pointers to these.
typedef struct WindowState WindowState;
typedef struct PendingChoice PendingChoice;
typedef struct PendingFile PendingFile;
typedef struct Popup Popup;
typedef struct {
    WindowState *owner;
    int kind;
    uint64_t id;
    // The widget fabrum places, or NULL for items and alerts.
    GtkWidget *widget;
    // What takes focus and text inside a composite: a text area's text
    // view, a stepper's spin button, a radio group's buttons' box.
    GtkWidget *inner;
    // A scrolled window's document (a GtkFixed) and its content's size.
    GtkWidget *document;
    double content_w, content_h;
    // Where fabrum last put the widget in its parent.
    double x, y;
    // The height of the last frame, for a label's line limit.
    double frame_h;
    // A menu item's action and the menu it is in.
    GSimpleAction *action;
    char *action_name;
    GMenu *menu;
    char *menu_title;
    char *title;
    char *key;
    // An alert: its dialog, what cancels it, and its buttons.
    GtkAlertDialog *alert;
    GCancellable *cancel;
    GPtrArray *buttons;
    bool showing;
    bool destroyed;
    unsigned pending;
    // Whether a field's text is being composed (a pre-edit is up).
    bool composing;
    // Whether a radio group is in a row.
    bool horizontal;
} Object;

static void limit_label_lines(Object *object);

static GtkApplication *application;
static GPtrArray *windows;
static bool quitting;
struct WindowState {
    fabrum_gtk_host host;
    GtkWindow *window;
    GtkWidget *overlay, *host_fixed;
    GPtrArray *canvases, *all_objects;
    atomic_bool frame_requested;
    // The timeout for a frame in the future (0 if none), and when it is due.
    guint frame_timer;
    gint64 frame_due;
    atomic_uint references;
    GSimpleActionGroup *actions;
    GMenu *menubar;
    fabrum_gtk_options options_copy;
    char *title_copy;
    GArray *host_upper;
    int captured_layer;
    double last_x, last_y;
    PendingChoice *pending_confirm;
    PendingFile *pending_file;
    Popup *popup;
    atomic_bool closed;
    // The input method for drawn text, and whether it has focus.
    GtkIMContext *im;
    bool im_focused;
    uint64_t im_generation, im_target;
    // The key codes held down, for telling a repeat from a press.
    guint held_keys[8];
    unsigned held_count;
    // The device scale of the last canvas surface drawn.
    double draw_scale;
    // How many canvas draws ran, and how long they took.
    uint64_t draw_count, draw_microseconds;
    // The accessibility nodes of drawn content by ID, and whether the
    // runtime builds the tree.
    GHashTable *ax_nodes;
    bool ax_on;
    uint64_t ax_focused;
};

// Lets the accessibility nodes of a window forget it (defined below).
static void ax_detach_all(WindowState *s);

static WindowState *retain_window(WindowState *s) {
    atomic_fetch_add(&s->references, 1);
    return s;
}
void fabrum_gtk_window_release(WindowState *s) {
    if (atomic_fetch_sub(&s->references, 1) != 1) return;
    if (windows) g_ptr_array_remove(windows, s);
    ax_detach_all(s);
    // GTK alert completion still owns its transient child until choose_finish.
    // Keep the hidden parent alive until all async native owners have drained.
    if (s->window) gtk_window_destroy(s->window);
    if (s->all_objects) g_ptr_array_unref(s->all_objects);
    if (s->canvases) g_ptr_array_unref(s->canvases);
    if (s->host_upper) g_array_unref(s->host_upper);
    if (s->host_fixed) g_object_unref(s->host_fixed);
    if (s->menubar) g_object_unref(s->menubar);
    if (s->actions) g_object_unref(s->actions);
    g_free(s->title_copy);
    g_free(s);
}

static void report(WindowState *s, uint64_t id, int kind, double number, const char *text) {
    if (s->closed) return;
    s->host.event(s->host.ctx, id, kind, number, text, text ? strlen(text) : 0);
}

static void run_frame(WindowState *s) {
    atomic_store(&s->frame_requested, false);
    if (s->closed || !s->overlay) return;
    s->host.frame(s->host.ctx, gtk_widget_get_width(s->overlay), gtk_widget_get_height(s->overlay));
}

static gboolean run_frame_idle(gpointer data) {
    WindowState *s = data;
    (void)data;
    if (atomic_load(&s->frame_requested)) run_frame(s);
    fabrum_gtk_window_release(s);
    return G_SOURCE_REMOVE;
}

// Asks for a frame soon. Safe from any thread; requests made before the
// frame runs are coalesced.
void fabrum_gtk_request_frame(WindowState *s) {
    if (s->closed || atomic_exchange(&s->frame_requested, true)) return;
    g_idle_add(run_frame_idle, retain_window(s));
}

// Cancels the timeout for a frame in the future. Main thread only.
void fabrum_gtk_cancel_frame(WindowState *s) {
    if (!s->frame_timer) return;
    // the destroy notify of the source releases its reference
    g_source_remove(s->frame_timer);
    s->frame_timer = 0;
}

static gboolean frame_timeout(gpointer data) {
    WindowState *s = data;
    s->frame_timer = 0;
    fabrum_gtk_request_frame(s);
    return G_SOURCE_REMOVE;
}

static void frame_timeout_done(gpointer data) {
    fabrum_gtk_window_release(data);
}

// Arms the one timeout of the window to request a frame in `delay_ms`, in
// place of an earlier one. A timeout due at the same time (within 2 ms)
// stays. Main thread only.
void fabrum_gtk_schedule_frame(WindowState *s, unsigned delay_ms) {
    if (s->closed) return;
    gint64 due = g_get_monotonic_time() + (gint64)delay_ms * 1000;
    if (s->frame_timer && llabs(s->frame_due - due) < 2000) return;
    fabrum_gtk_cancel_frame(s);
    s->frame_due = due;
    s->frame_timer = g_timeout_add_full(G_PRIORITY_DEFAULT, delay_ms, frame_timeout, retain_window(s), frame_timeout_done);
}

typedef struct {
    void (*callback)(void *ctx);
    void *ctx;
    guint source;
} MainCall;
static GList *main_calls;
static GMutex main_calls_lock;

// Calls a `fabrum_gtk_run_on_main` callback once: it returns nothing, so
// it can't be a GSourceFunc, whose result says whether to call it again.
static gboolean run_main_call(gpointer data) {
    MainCall *call = data;
    g_mutex_lock(&main_calls_lock);
    main_calls = g_list_remove(main_calls, call);
    g_mutex_unlock(&main_calls_lock);
    call->callback(call->ctx);
    g_free(call);
    return G_SOURCE_REMOVE;
}

void fabrum_gtk_run_on_main(void (*callback)(void *ctx), void *ctx) {
    MainCall *call = g_new(MainCall, 1);
    call->callback = callback;
    call->ctx = ctx;
    g_mutex_lock(&main_calls_lock);
    call->source = g_idle_add(run_main_call, call);
    main_calls = g_list_prepend(main_calls, call);
    g_mutex_unlock(&main_calls_lock);
}

void fabrum_gtk_cancel_main(void *ctx) {
    g_mutex_lock(&main_calls_lock);
    GList *entry = main_calls;
    while (entry) {
        GList *next = entry->next;
        MainCall *call = entry->data;
        if (call->ctx == ctx) { g_source_remove(call->source); main_calls = g_list_delete_link(main_calls, entry); g_free(call); }
        entry = next;
    }
    g_mutex_unlock(&main_calls_lock);
}

static Object *object_of(void *handle) {
    return (Object *)handle;
}

static Object *object_of_widget(GtkWidget *widget) {
    while (widget) {
        Object *object = g_object_get_data(G_OBJECT(widget), "fabrum-object");
        if (object) return object;
        widget = gtk_widget_get_parent(widget);
    }
    return NULL;
}

static int layer_of(GtkWidget *widget) {
    gpointer data = g_object_get_data(G_OBJECT(widget), "fabrum-layer");
    return data ? GPOINTER_TO_INT(data) - 1 : -1;
}

// Accessibility of drawn content
//
// Drawn nodes (`a11y.zig`) are small widgets that draw nothing: a
// `FabrumNode` for each node, a child of its parent node or of the base
// canvas. GTK makes the AT-SPI objects from the widget tree. A widget
// is needed because GTK offers the Action interface of AT-SPI for widgets
// only: the actions of a node are GActions of the widget. The base canvas
// is a `FabrumCanvas`, a drawing area that lays out these children.
// A GTK older than 4.14 has no `GtkAccessibleText`, so its text nodes are
// plain nodes with a label, see `FABRUM_HAS_ACCESSIBLE_TEXT`.

#if GTK_CHECK_VERSION(4, 14, 0)
#define FABRUM_HAS_ACCESSIBLE_TEXT 1
#endif

// The roles, flags and actions of a node, as in `a11y.zig`.
enum {
    AXR_NONE, AXR_GROUP, AXR_TEXT, AXR_HEADING, AXR_IMAGE, AXR_BUTTON, AXR_LINK, AXR_CHECKBOX, AXR_SWITCH,
    AXR_RADIO, AXR_SLIDER, AXR_PROGRESS, AXR_TEXT_INPUT, AXR_SPIN_BUTTON, AXR_POPUP_BUTTON, AXR_LIST,
    AXR_LIST_ITEM, AXR_TAB, AXR_DIALOG, AXR_MENU, AXR_MENU_ITEM, AXR_NATIVE,
};
enum {
    AXF_CHECKED_PRESENT = 1u << 0, AXF_CHECKED = 1u << 1, AXF_SELECTED_PRESENT = 1u << 2, AXF_SELECTED = 1u << 3,
    AXF_EXPANDED_PRESENT = 1u << 4, AXF_EXPANDED = 1u << 5, AXF_DISABLED = 1u << 6, AXF_BUSY = 1u << 7,
    AXF_FOCUSABLE = 1u << 8, AXF_FOCUSED = 1u << 9, AXF_NATIVE = 1u << 10, AXF_INDEX_PRESENT = 1u << 11,
    AXF_COUNT_PRESENT = 1u << 12, AXF_LINK = 1u << 13, AXF_DOM_TEXT = 1u << 14,
};
enum { AXA_PRESS, AXA_FOCUS, AXA_INCREMENT, AXA_DECREMENT, AXA_SET_VALUE, AXA_SCROLL_INTO_VIEW, AXA_COUNT };
static const char *const ax_action_names[AXA_COUNT] = { "press", "focus", "increment", "decrement", "set-value", "scroll-into-view" };

// One node of the tree, as in gtk.zig. Strings are valid for the call.
typedef struct {
    uint64_t id, parent, owner, native;
    int role;
    unsigned flags, actions, level;
    double x, y, w, h;
    long index, count;
    const char *label;
    size_t label_len;
    int value_kind; // 0 none, 1 text, 2 number
    const char *text;
    size_t text_len;
    double now, min, max;
} fabrum_gtk_ax_node;

typedef struct _FabrumNode {
    GtkWidget parent_instance;
    uint64_t id;
    WindowState *window;
    int ax_role;
    // In window points.
    double x, y, w, h;
    unsigned flags, actions, level;
    long index, count;
    int value_kind;
    double now, min, max;
    char *label, *text;
    GSimpleAction *action[AXA_COUNT];
    // While a tree is applied.
    uint64_t seen;
    struct _FabrumNode *last_child;
} FabrumNode;
typedef struct { GtkWidgetClass parent_class; } FabrumNodeClass;
typedef struct { FabrumNode parent_instance; } FabrumTextNode;
typedef struct { FabrumNodeClass parent_class; } FabrumTextNodeClass;
typedef struct { FabrumNode parent_instance; } FabrumRangeNode;
typedef struct { FabrumNodeClass parent_class; } FabrumRangeNodeClass;

GType fabrum_node_get_type(void);
GType fabrum_text_node_get_type(void);
GType fabrum_range_node_get_type(void);
#define FABRUM_TYPE_NODE (fabrum_node_get_type())
#define FABRUM_NODE(o) G_TYPE_CHECK_INSTANCE_CAST((o), FABRUM_TYPE_NODE, FabrumNode)
#define FABRUM_IS_NODE(o) G_TYPE_CHECK_INSTANCE_TYPE((o), FABRUM_TYPE_NODE)

typedef struct {
    GtkDrawingArea parent_instance;
    WindowState *window;
    // Whether this canvas holds the accessibility tree of the window.
    bool root;
    uint64_t seen;
    FabrumNode *last_child;
} FabrumCanvas;
typedef struct { GtkDrawingAreaClass parent_class; } FabrumCanvasClass;
GType fabrum_canvas_get_type(void);
#define FABRUM_TYPE_CANVAS (fabrum_canvas_get_type())
#define FABRUM_CANVAS(o) G_TYPE_CHECK_INSTANCE_CAST((o), FABRUM_TYPE_CANVAS, FabrumCanvas)
#define FABRUM_IS_CANVAS(o) G_TYPE_CHECK_INSTANCE_TYPE((o), FABRUM_TYPE_CANVAS)

static GtkWidget *canvas_at(WindowState *s, unsigned layer);

static void ax_sync_focus(WindowState *s, bool force);

static void allocate_nodes(GtkWidget *widget, double origin_x, double origin_y) {
    for (GtkWidget *child = gtk_widget_get_first_child(widget); child; child = gtk_widget_get_next_sibling(child)) {
        if (!FABRUM_IS_NODE(child)) continue;
        FabrumNode *node = FABRUM_NODE(child);
        graphene_point_t at = GRAPHENE_POINT_INIT((float)(node->x - origin_x), (float)(node->y - origin_y));
        gtk_widget_allocate(child, MAX(0, (int)ceil(node->w)), MAX(0, (int)ceil(node->h)), -1, gsk_transform_translate(NULL, &at));
    }
}

static void unparent_nodes(GtkWidget *widget) {
    GtkWidget *child;
    while ((child = gtk_widget_get_first_child(widget))) gtk_widget_unparent(child);
}

// FabrumNode

static GtkAccessibleInterface *node_parent_accessible;

static gboolean node_platform_state(GtkAccessible *accessible, GtkAccessiblePlatformState state) {
    FabrumNode *node = FABRUM_NODE(accessible);
    switch (state) {
    case GTK_ACCESSIBLE_PLATFORM_STATE_FOCUSABLE:
        return (node->flags & AXF_FOCUSABLE) != 0;
    default:
        // the focused state is the widget's own: the focused node has GTK focus
        return node_parent_accessible->get_platform_state(accessible, state);
    }
}

static void node_accessible_init(GtkAccessibleInterface *iface) {
    node_parent_accessible = g_type_interface_peek_parent(iface);
    iface->get_platform_state = node_platform_state;
}

G_DEFINE_TYPE_WITH_CODE(FabrumNode, fabrum_node, GTK_TYPE_WIDGET, G_IMPLEMENT_INTERFACE(GTK_TYPE_ACCESSIBLE, node_accessible_init))

static void node_measure(GtkWidget *widget, GtkOrientation orientation, int for_size, int *minimum, int *natural, int *minimum_baseline, int *natural_baseline) {
    (void)widget; (void)orientation; (void)for_size;
    *minimum = *natural = 0;
    *minimum_baseline = *natural_baseline = -1;
}

static void node_size_allocate(GtkWidget *widget, int width, int height, int baseline) {
    (void)width; (void)height; (void)baseline;
    FabrumNode *node = FABRUM_NODE(widget);
    allocate_nodes(widget, node->x, node->y);
}

static void node_dispose(GObject *object) {
    FabrumNode *node = FABRUM_NODE(object);
    unparent_nodes(GTK_WIDGET(object));
    if (node->window && node->window->ax_nodes) g_hash_table_remove(node->window->ax_nodes, &node->id);
    node->window = NULL;
    for (int i = 0; i < AXA_COUNT; i++) g_clear_object(&node->action[i]);
    G_OBJECT_CLASS(fabrum_node_parent_class)->dispose(object);
}

static void node_finalize(GObject *object) {
    FabrumNode *node = FABRUM_NODE(object);
    g_free(node->label);
    g_free(node->text);
    G_OBJECT_CLASS(fabrum_node_parent_class)->finalize(object);
}

static void fabrum_node_class_init(FabrumNodeClass *class) {
    GObjectClass *object_class = G_OBJECT_CLASS(class);
    GtkWidgetClass *widget_class = GTK_WIDGET_CLASS(class);
    object_class->dispose = node_dispose;
    object_class->finalize = node_finalize;
    widget_class->measure = node_measure;
    widget_class->size_allocate = node_size_allocate;
}

static void node_action_activated(GSimpleAction *action, GVariant *parameter, gpointer data) {
    FabrumNode *node = data;
    (void)parameter;
    WindowState *s = node->window;
    if (!s || s->closed) return;
    int kind = GPOINTER_TO_INT(g_object_get_data(G_OBJECT(action), "fabrum-action"));
    s->host.ax_action(s->host.ctx, node->id, kind, 0);
    if (kind == AXA_FOCUS && s->ax_nodes) {
        // GTK focus follows at once; the next frame says where the focus is
        s->ax_focused = node->id;
        ax_sync_focus(s, true);
    }
}

static void fabrum_node_init(FabrumNode *node) {
    GtkWidget *widget = GTK_WIDGET(node);
    gtk_widget_set_can_target(widget, FALSE);
    // only the focused node is focusable. Keys that reach it are the base
    // canvas's: it is in layer 0.
    gtk_widget_set_focusable(widget, FALSE);
    g_object_set_data(G_OBJECT(widget), "fabrum-layer", GINT_TO_POINTER(1));
    GSimpleActionGroup *group = g_simple_action_group_new();
    for (int i = 0; i < AXA_COUNT; i++) {
        node->action[i] = g_simple_action_new(ax_action_names[i], NULL);
        g_object_set_data(G_OBJECT(node->action[i]), "fabrum-action", GINT_TO_POINTER(i));
        g_simple_action_set_enabled(node->action[i], FALSE);
        g_signal_connect(node->action[i], "activate", G_CALLBACK(node_action_activated), node);
        g_action_map_add_action(G_ACTION_MAP(group), G_ACTION(node->action[i]));
    }
    gtk_widget_insert_action_group(widget, "fabrum", G_ACTION_GROUP(group));
    g_object_unref(group);
}

// FabrumTextNode: the text of a node for the Text interface of AT-SPI.

#ifdef FABRUM_HAS_ACCESSIBLE_TEXT
static const char *text_node_text(GtkAccessibleText *self) {
    FabrumNode *node = FABRUM_NODE(self);
    // a text input's text is its value; the text of other nodes is the label
    if (node->ax_role == AXR_TEXT_INPUT) return node->text ? node->text : "";
    return node->label ? node->label : "";
}

static GBytes *text_node_contents(GtkAccessibleText *self, unsigned start, unsigned end) {
    const char *text = text_node_text(self);
    glong length = g_utf8_strlen(text, -1);
    if (end > (unsigned)length) end = (unsigned)length;
    if (start > end) start = end;
    const char *from = g_utf8_offset_to_pointer(text, start);
    const char *to = g_utf8_offset_to_pointer(text, end);
    return g_bytes_new(from, (gsize)(to - from));
}

static GBytes *text_node_contents_at(GtkAccessibleText *self, unsigned offset, GtkAccessibleTextGranularity granularity, unsigned *start, unsigned *end) {
    const char *text = text_node_text(self);
    unsigned length = (unsigned)g_utf8_strlen(text, -1);
    if (offset > length) offset = length;
    unsigned from = 0, to = length;
    if (granularity == GTK_ACCESSIBLE_TEXT_GRANULARITY_CHARACTER) {
        from = offset;
        to = MIN(offset + 1, length);
    } else if (granularity == GTK_ACCESSIBLE_TEXT_GRANULARITY_WORD) {
        // from the start of the word at `offset` to the start of the next
        const char *p = g_utf8_offset_to_pointer(text, offset);
        from = offset;
        while (from > 0 && !g_unichar_isspace(g_utf8_get_char(g_utf8_offset_to_pointer(text, from - 1)))) from--;
        to = offset;
        while (to < length && !g_unichar_isspace(g_utf8_get_char(g_utf8_offset_to_pointer(text, to)))) to++;
        while (to < length && g_unichar_isspace(g_utf8_get_char(g_utf8_offset_to_pointer(text, to)))) to++;
        (void)p;
    }
    // sentence, line and paragraph: the whole text, as it is one paragraph
    *start = from;
    *end = to;
    return text_node_contents(self, from, to);
}

static unsigned text_node_caret(GtkAccessibleText *self) {
    (void)self;
    return 0;
}

static gboolean text_node_selection(GtkAccessibleText *self, gsize *n_ranges, GtkAccessibleTextRange **ranges) {
    (void)self;
    *n_ranges = 0;
    *ranges = NULL;
    return FALSE;
}

static gboolean text_node_attributes(GtkAccessibleText *self, unsigned offset, gsize *n_ranges, GtkAccessibleTextRange **ranges, char ***names, char ***values) {
    (void)self; (void)offset;
    *n_ranges = 0;
    *ranges = NULL;
    *names = NULL;
    *values = NULL;
    return FALSE;
}

static void text_node_default_attributes(GtkAccessibleText *self, char ***names, char ***values) {
    (void)self;
    *names = g_new0(char *, 1);
    *values = g_new0(char *, 1);
}

static void text_node_iface_init(GtkAccessibleTextInterface *iface) {
    iface->get_contents = text_node_contents;
    iface->get_contents_at = text_node_contents_at;
    iface->get_caret_position = text_node_caret;
    iface->get_selection = text_node_selection;
    iface->get_attributes = text_node_attributes;
    iface->get_default_attributes = text_node_default_attributes;
}

G_DEFINE_TYPE_WITH_CODE(FabrumTextNode, fabrum_text_node, FABRUM_TYPE_NODE, G_IMPLEMENT_INTERFACE(GTK_TYPE_ACCESSIBLE_TEXT, text_node_iface_init))
#else
G_DEFINE_TYPE(FabrumTextNode, fabrum_text_node, FABRUM_TYPE_NODE)
#endif
static void fabrum_text_node_class_init(FabrumTextNodeClass *class) { (void)class; }
static void fabrum_text_node_init(FabrumTextNode *node) { (void)node; }

// FabrumRangeNode: a number that assistive technology can set.

static gboolean range_node_set_value(GtkAccessibleRange *self, double value) {
    FabrumNode *node = FABRUM_NODE(self);
    WindowState *s = node->window;
    if (!s || s->closed || !(node->actions & (1u << AXA_SET_VALUE))) return FALSE;
    return s->host.ax_action(s->host.ctx, node->id, AXA_SET_VALUE, value);
}

static void range_node_iface_init(GtkAccessibleRangeInterface *iface) {
    iface->set_current_value = range_node_set_value;
}

G_DEFINE_TYPE_WITH_CODE(FabrumRangeNode, fabrum_range_node, FABRUM_TYPE_NODE, G_IMPLEMENT_INTERFACE(GTK_TYPE_ACCESSIBLE_RANGE, range_node_iface_init))
static void fabrum_range_node_class_init(FabrumRangeNodeClass *class) { (void)class; }
static void fabrum_range_node_init(FabrumRangeNode *node) { (void)node; }

// FabrumCanvas

static GtkAccessibleInterface *canvas_parent_accessible;

static GtkAccessible *canvas_first_child(GtkAccessible *accessible) {
    FabrumCanvas *canvas = FABRUM_CANVAS(accessible);
    WindowState *s = canvas->window;
    // The first query of assistive technology turns the tree on. The first
    // frame after it makes the nodes, and GTK tells the client that they
    // came.
    if (canvas->root && s && !s->ax_on && !s->closed) {
        s->ax_on = true;
        s->host.ax_state(s->host.ctx, 1);
    }
    return canvas_parent_accessible->get_first_accessible_child(accessible);
}

static void canvas_accessible_init(GtkAccessibleInterface *iface) {
    canvas_parent_accessible = g_type_interface_peek_parent(iface);
    iface->get_first_accessible_child = canvas_first_child;
}

G_DEFINE_TYPE_WITH_CODE(FabrumCanvas, fabrum_canvas, GTK_TYPE_DRAWING_AREA, G_IMPLEMENT_INTERFACE(GTK_TYPE_ACCESSIBLE, canvas_accessible_init))

static void canvas_size_allocate(GtkWidget *widget, int width, int height, int baseline) {
    GTK_WIDGET_CLASS(fabrum_canvas_parent_class)->size_allocate(widget, width, height, baseline);
    allocate_nodes(widget, 0, 0);
}

static void canvas_dispose(GObject *object) {
    unparent_nodes(GTK_WIDGET(object));
    G_OBJECT_CLASS(fabrum_canvas_parent_class)->dispose(object);
}

static void fabrum_canvas_class_init(FabrumCanvasClass *class) {
    G_OBJECT_CLASS(class)->dispose = canvas_dispose;
    GTK_WIDGET_CLASS(class)->size_allocate = canvas_size_allocate;
}

static void fabrum_canvas_init(FabrumCanvas *canvas) { (void)canvas; }

static void ax_detach_all(WindowState *s) {
    if (!s->ax_nodes) return;
    GHashTableIter it;
    gpointer value;
    g_hash_table_iter_init(&it, s->ax_nodes);
    while (g_hash_table_iter_next(&it, NULL, &value)) ((FabrumNode *)value)->window = NULL;
    g_hash_table_destroy(s->ax_nodes);
    s->ax_nodes = NULL;
}

// Applying a tree

static GtkAccessibleRole ax_gtk_role(int role) {
    switch (role) {
    case AXR_GROUP: return GTK_ACCESSIBLE_ROLE_GROUP;
    case AXR_TEXT: return GTK_ACCESSIBLE_ROLE_LABEL;
    case AXR_HEADING: return GTK_ACCESSIBLE_ROLE_HEADING;
    case AXR_IMAGE: return GTK_ACCESSIBLE_ROLE_IMG;
    case AXR_BUTTON: return GTK_ACCESSIBLE_ROLE_BUTTON;
    case AXR_LINK: return GTK_ACCESSIBLE_ROLE_LINK;
    case AXR_CHECKBOX: return GTK_ACCESSIBLE_ROLE_CHECKBOX;
    case AXR_SWITCH: return GTK_ACCESSIBLE_ROLE_SWITCH;
    case AXR_RADIO: return GTK_ACCESSIBLE_ROLE_RADIO;
    case AXR_SLIDER: return GTK_ACCESSIBLE_ROLE_SLIDER;
    case AXR_PROGRESS: return GTK_ACCESSIBLE_ROLE_PROGRESS_BAR;
    case AXR_TEXT_INPUT: return GTK_ACCESSIBLE_ROLE_TEXT_BOX;
    case AXR_SPIN_BUTTON: return GTK_ACCESSIBLE_ROLE_SPIN_BUTTON;
    case AXR_POPUP_BUTTON: return GTK_ACCESSIBLE_ROLE_COMBO_BOX;
    case AXR_LIST: return GTK_ACCESSIBLE_ROLE_LIST;
    case AXR_LIST_ITEM: return GTK_ACCESSIBLE_ROLE_LIST_ITEM;
    case AXR_TAB: return GTK_ACCESSIBLE_ROLE_TAB;
    case AXR_DIALOG: return GTK_ACCESSIBLE_ROLE_DIALOG;
    case AXR_MENU: return GTK_ACCESSIBLE_ROLE_MENU;
    case AXR_MENU_ITEM: return GTK_ACCESSIBLE_ROLE_MENU_ITEM;
    default: return GTK_ACCESSIBLE_ROLE_GENERIC;
    }
}

static GType ax_node_type(int role) {
    switch (role) {
    case AXR_TEXT: case AXR_HEADING: case AXR_TEXT_INPUT: return fabrum_text_node_get_type();
    case AXR_SLIDER: case AXR_SPIN_BUTTON: case AXR_PROGRESS: return fabrum_range_node_get_type();
    default: return fabrum_node_get_type();
    }
}

static FabrumNode *ax_make_node(WindowState *s, const fabrum_gtk_ax_node *in) {
    FabrumNode *node = g_object_new(ax_node_type(in->role), "accessible-role", ax_gtk_role(in->role), NULL);
    node->id = in->id;
    node->window = s;
    node->ax_role = in->role;
    node->value_kind = -1;
    node->index = node->count = -1;
    g_hash_table_insert(s->ax_nodes, &node->id, node);
    return node;
}

static void ax_update_properties(FabrumNode *node, const fabrum_gtk_ax_node *in) {
    GtkAccessible *accessible = GTK_ACCESSIBLE(node);
    char *label = g_strndup(in->label, in->label_len);
    if (!node->label || strcmp(node->label, label) != 0) {
        g_free(node->label);
        node->label = label;
        gtk_accessible_update_property(accessible, GTK_ACCESSIBLE_PROPERTY_LABEL, node->label, -1);
    } else g_free(label);
    if (in->value_kind == 1) {
        char *text = g_strndup(in->text, in->text_len);
        if (!node->text || strcmp(node->text, text) != 0) {
            g_free(node->text);
            node->text = text;
            gtk_accessible_update_property(accessible, GTK_ACCESSIBLE_PROPERTY_VALUE_TEXT, node->text, -1);
        } else g_free(text);
    } else if (node->text) {
        g_clear_pointer(&node->text, g_free);
    }
    if (in->value_kind == 2 && (node->value_kind != 2 || node->now != in->now || node->min != in->min || node->max != in->max)) {
        gtk_accessible_update_property(accessible, GTK_ACCESSIBLE_PROPERTY_VALUE_MIN, in->min, GTK_ACCESSIBLE_PROPERTY_VALUE_MAX, in->max, GTK_ACCESSIBLE_PROPERTY_VALUE_NOW, in->now, -1);
    }
    if (node->value_kind == 2 && in->value_kind != 2) {
        gtk_accessible_reset_property(accessible, GTK_ACCESSIBLE_PROPERTY_VALUE_MIN);
        gtk_accessible_reset_property(accessible, GTK_ACCESSIBLE_PROPERTY_VALUE_MAX);
        gtk_accessible_reset_property(accessible, GTK_ACCESSIBLE_PROPERTY_VALUE_NOW);
    }
    if (node->value_kind == 1 && in->value_kind != 1) gtk_accessible_reset_property(accessible, GTK_ACCESSIBLE_PROPERTY_VALUE_TEXT);
    node->value_kind = in->value_kind;
    node->now = in->now;
    node->min = in->min;
    node->max = in->max;
    if (node->level != in->level) {
        node->level = in->level;
        if (in->level > 0) gtk_accessible_update_property(accessible, GTK_ACCESSIBLE_PROPERTY_LEVEL, (int)in->level, -1);
    }
    if (((node->index != in->index) || (node->count != in->count)) && (in->index >= 0 || in->count >= 0)) {
        if (in->index >= 0) gtk_accessible_update_relation(accessible, GTK_ACCESSIBLE_RELATION_POS_IN_SET, (int)in->index + 1, -1);
        if (in->count >= 0) gtk_accessible_update_relation(accessible, GTK_ACCESSIBLE_RELATION_SET_SIZE, (int)in->count, -1);
        // GTK 4.14's AT-SPI does not export the place in a set. The
        // description says it, as a screen reader reads it after the name.
        char *where = in->index >= 0 && in->count >= 0 ? g_strdup_printf("%ld of %ld", in->index + 1, in->count)
            : in->count >= 0 ? g_strdup_printf("%ld items", in->count) : NULL;
        if (where) gtk_accessible_update_property(accessible, GTK_ACCESSIBLE_PROPERTY_DESCRIPTION, where, -1);
        g_free(where);
    }
    if ((node->index >= 0 || node->count >= 0) && in->index < 0 && in->count < 0) {
        // the node left its set
        gtk_accessible_reset_relation(accessible, GTK_ACCESSIBLE_RELATION_POS_IN_SET);
        gtk_accessible_reset_relation(accessible, GTK_ACCESSIBLE_RELATION_SET_SIZE);
        gtk_accessible_reset_property(accessible, GTK_ACCESSIBLE_PROPERTY_DESCRIPTION);
    }
    node->index = in->index;
    node->count = in->count;
}

static void ax_update_states(FabrumNode *node, unsigned flags, bool first) {
    GtkAccessible *accessible = GTK_ACCESSIBLE(node);
    unsigned changed = first ? ~0u : (node->flags ^ flags);
    // a state that the node no longer has is reset: it is not false, it is not there
    if (changed & (AXF_CHECKED_PRESENT | AXF_CHECKED)) {
        if (flags & AXF_CHECKED_PRESENT)
            gtk_accessible_update_state(accessible, GTK_ACCESSIBLE_STATE_CHECKED, (flags & AXF_CHECKED) ? GTK_ACCESSIBLE_TRISTATE_TRUE : GTK_ACCESSIBLE_TRISTATE_FALSE, -1);
        else if (!first) gtk_accessible_reset_state(accessible, GTK_ACCESSIBLE_STATE_CHECKED);
    }
    if (changed & (AXF_SELECTED_PRESENT | AXF_SELECTED)) {
        if (flags & AXF_SELECTED_PRESENT) gtk_accessible_update_state(accessible, GTK_ACCESSIBLE_STATE_SELECTED, (flags & AXF_SELECTED) != 0, -1);
        else if (!first) gtk_accessible_reset_state(accessible, GTK_ACCESSIBLE_STATE_SELECTED);
    }
    if (changed & (AXF_EXPANDED_PRESENT | AXF_EXPANDED)) {
        if (flags & AXF_EXPANDED_PRESENT) gtk_accessible_update_state(accessible, GTK_ACCESSIBLE_STATE_EXPANDED, (flags & AXF_EXPANDED) != 0, -1);
        else if (!first) gtk_accessible_reset_state(accessible, GTK_ACCESSIBLE_STATE_EXPANDED);
    }
    if (changed & AXF_DISABLED) gtk_accessible_update_state(accessible, GTK_ACCESSIBLE_STATE_DISABLED, (flags & AXF_DISABLED) != 0, -1);
    if (changed & AXF_BUSY) gtk_accessible_update_state(accessible, GTK_ACCESSIBLE_STATE_BUSY, (flags & AXF_BUSY) != 0, -1);
    node->flags = flags;
}

static void ax_update_actions(FabrumNode *node, unsigned actions) {
    node->actions = actions;
    for (int i = 0; i < AXA_COUNT; i++) {
        // `set_value` is the Value interface's, not an action of its own
        bool on = (actions & (1u << i)) != 0 && i != AXA_SET_VALUE;
        if (g_action_get_enabled(G_ACTION(node->action[i])) != on) g_simple_action_set_enabled(node->action[i], on);
    }
}

// The widget that holds a node: its parent node, or the base canvas when
// the parent is native, hidden or missing.
void fabrum_gtk_ax_update(WindowState *s, const fabrum_gtk_ax_node *nodes, size_t count, uint64_t focused) {
    if (s->closed || !s->canvases || s->canvases->len == 0) return;
    FabrumCanvas *canvas = FABRUM_CANVAS(g_ptr_array_index(s->canvases, 0));
    if (!s->ax_nodes) s->ax_nodes = g_hash_table_new(g_int64_hash, g_int64_equal);
    static uint64_t generation;
    uint64_t now = ++generation;
    canvas->last_child = NULL;
    // the effective parent of each node and of each placeholder, by ID
    GHashTable *holder = g_hash_table_new(g_int64_hash, g_int64_equal);
    for (size_t i = 0; i < count; i++) {
        const fabrum_gtk_ax_node *in = &nodes[i];
        GtkWidget *parent_widget = GTK_WIDGET(canvas);
        if (in->parent) {
            gpointer found = g_hash_table_lookup(holder, &in->parent);
            if (found) parent_widget = found;
        }
        // A native placeholder: the native widget is in the GTK tree already.
        // A node with a native ID and its own role (a list in a native
        // scroll view) is a node like the others.
        if (in->role == AXR_NATIVE || (in->flags & AXF_DOM_TEXT)) {
            // a native widget is in the GTK tree already: what is inside
            // it goes to the holder of the placeholder
            g_hash_table_insert(holder, (gpointer)&in->id, parent_widget);
            continue;
        }
        FabrumNode *node = g_hash_table_lookup(s->ax_nodes, &in->id);
        if (node && node->ax_role != in->role) {
            // a role cannot change once the widget has it: make a new one
            g_object_ref(node);
            gtk_widget_unparent(GTK_WIDGET(node));
            g_hash_table_remove(s->ax_nodes, &node->id);
            node->window = NULL;
            g_object_unref(node);
            node = NULL;
        }
        bool first = false;
        if (!node) {
            node = ax_make_node(s, in);
            first = true;
        }
        node->seen = now;
        node->x = in->x;
        node->y = in->y;
        node->w = in->w;
        node->h = in->h;
        // place it after the node before it in the same parent
        FabrumNode *last = FABRUM_IS_NODE(parent_widget) ? FABRUM_NODE(parent_widget)->last_child : canvas->last_child;
        GtkWidget *widget = GTK_WIDGET(node);
        GtkWidget *after = last ? GTK_WIDGET(last) : NULL;
        GtkWidget *current = gtk_widget_get_parent(widget);
        if (current != parent_widget) {
            // a new node is floating: its parent owns it once it is placed
            if (current) {
                g_object_ref(node);
                gtk_widget_unparent(widget);
            }
            gtk_widget_insert_after(widget, parent_widget, after);
            if (current) g_object_unref(node);
        } else if (gtk_widget_get_prev_sibling(widget) != after) {
            gtk_widget_insert_after(widget, parent_widget, after);
        }
        if (FABRUM_IS_NODE(parent_widget)) FABRUM_NODE(parent_widget)->last_child = node;
        else canvas->last_child = node;
        node->last_child = NULL;
        ax_update_properties(node, in);
        ax_update_states(node, in->flags, first);
        ax_update_actions(node, in->actions);
        g_hash_table_insert(holder, &node->id, node);
    }
    // remove what the tree has no more
    GPtrArray *stale = g_ptr_array_new_with_free_func(g_object_unref);
    GHashTableIter it;
    gpointer value;
    g_hash_table_iter_init(&it, s->ax_nodes);
    while (g_hash_table_iter_next(&it, NULL, &value)) {
        FabrumNode *node = value;
        if (node->seen != now) g_ptr_array_add(stale, g_object_ref(node));
    }
    for (guint i = 0; i < stale->len; i++) {
        // another reference can keep the widget alive: it must leave the
        // table and stop reaching the window at once
        FabrumNode *node = g_ptr_array_index(stale, i);
        g_hash_table_remove(s->ax_nodes, &node->id);
        node->window = NULL;
    }
    for (guint i = 0; i < stale->len; i++) gtk_widget_unparent(g_ptr_array_index(stale, i));
    g_ptr_array_unref(stale);
    g_hash_table_destroy(holder);
    s->ax_focused = focused;
    ax_sync_focus(s, false);
    gtk_widget_queue_allocate(GTK_WIDGET(canvas));
}

// Puts GTK focus on the focused node. That is how AT-SPI hears of the focus:
// GTK sends the focus events of the widget that gets it. Only when the focus
// is in drawn content already (on the base canvas or a node): GTK focus on a
// native widget stays, unless an action of assistive technology (`force`)
// asked for the node.
static void ax_sync_focus(WindowState *s, bool force) {
    if (!s->window || !s->canvases || s->canvases->len == 0 || !s->ax_nodes) return;
    GtkWidget *base = g_ptr_array_index(s->canvases, 0);
    GtkWidget *current = gtk_window_get_focus(s->window);
    // an action of assistive technology takes the focus from a native widget too
    if (!force && current && current != base && !FABRUM_IS_NODE(current)) return;
    FabrumNode *want = s->ax_focused ? g_hash_table_lookup(s->ax_nodes, &s->ax_focused) : NULL;
    if (want && (want->flags & AXF_FOCUSABLE) == 0) want = NULL;
    if (want) {
        if (current == GTK_WIDGET(want)) return;
        gtk_widget_set_focusable(GTK_WIDGET(want), TRUE);
        gtk_widget_grab_focus(GTK_WIDGET(want));
    } else if (current && FABRUM_IS_NODE(current)) {
        gtk_widget_grab_focus(base);
    }
    // only the focused node can take focus
    GHashTableIter it;
    gpointer value;
    g_hash_table_iter_init(&it, s->ax_nodes);
    while (g_hash_table_iter_next(&it, NULL, &value)) {
        GtkWidget *widget = GTK_WIDGET(value);
        if (widget != gtk_window_get_focus(s->window) && gtk_widget_get_focusable(widget)) gtk_widget_set_focusable(widget, FALSE);
    }
}

// What automation reads: the nodes below the base canvas, one for each
// line as `depth role label flags`. Returns the length written.
static void ax_dump_children(GtkWidget *parent, int depth, GString *out) {
    for (GtkWidget *child = gtk_widget_get_first_child(parent); child; child = gtk_widget_get_next_sibling(child)) {
        if (!FABRUM_IS_NODE(child)) continue;
        FabrumNode *node = FABRUM_NODE(child);
        GtkAccessibleRole role = gtk_accessible_get_accessible_role(GTK_ACCESSIBLE(node));
        g_string_append_printf(out, "%*s%d|%s|%u|%u\n", depth * 2, "", (int)role, node->label ? node->label : "", node->flags, node->actions);
        ax_dump_children(child, depth + 1, out);
    }
}

size_t fabrum_gtk_ax_dump(WindowState *s, char *out, size_t cap) {
    if (!cap) return 0;
    GString *text = g_string_new(NULL);
    if (s->canvases && s->canvases->len) ax_dump_children(g_ptr_array_index(s->canvases, 0), 0, text);
    size_t n = MIN(text->len, cap - 1);
    memcpy(out, text->str, n);
    out[n] = 0;
    g_string_free(text, TRUE);
    return n;
}

// Does action `action` of the node with `role` (a GtkAccessibleRole) and
// `label` through its GAction, as an AT-SPI client does with `doAction`.
bool fabrum_gtk_ax_perform(WindowState *s, const char *label, int action) {
    if (!s->ax_nodes || action < 0 || action >= AXA_COUNT) return false;
    GHashTableIter it;
    gpointer value;
    g_hash_table_iter_init(&it, s->ax_nodes);
    while (g_hash_table_iter_next(&it, NULL, &value)) {
        FabrumNode *node = value;
        if (node->label && strcmp(node->label, label) == 0 && g_action_get_enabled(G_ACTION(node->action[action]))) {
            char name[64];
            g_snprintf(name, sizeof name, "fabrum.%s", ax_action_names[action]);
            return gtk_widget_activate_action(GTK_WIDGET(node), name, NULL);
        }
    }
    return false;
}

// Asks for the tree, as the first query of assistive technology does.
void fabrum_gtk_ax_enable(WindowState *s) {
    if (s->ax_on || s->closed) return;
    s->ax_on = true;
    s->host.ax_state(s->host.ctx, 1);
}

// Canvas layers

static void canvas_draw(GtkDrawingArea *area, cairo_t *cr, int width, int height, gpointer data) {
    WindowState *s = data;
    (void)data;
    if (s->closed) return;
    // GTK gives a canvas a surface of the window's scale, so drawn content
    // is sharp on a scaled display; automation reads it back
    double scale_x = 1, scale_y = 1;
    cairo_surface_get_device_scale(cairo_get_target(cr), &scale_x, &scale_y);
    s->draw_scale = scale_x;
    gint64 started = g_get_monotonic_time();
    s->host.draw_layer(s->host.ctx, (unsigned)layer_of(GTK_WIDGET(area)), cr, width, height);
    s->draw_count++;
    s->draw_microseconds += (uint64_t)(g_get_monotonic_time() - started);
}

static void base_resized(GtkDrawingArea *area, int width, int height, gpointer data) {
    WindowState *s = data;
    (void)area;
    (void)data;
    if (width > 0 && height > 0 && s->window) run_frame(s);
}

static GtkWidget *canvas_at(WindowState *s, unsigned layer) {
    while (s->canvases->len <= layer) {
        GtkWidget *canvas = g_object_new(FABRUM_TYPE_CANVAS, NULL);
        FABRUM_CANVAS(canvas)->window = s;
        FABRUM_CANVAS(canvas)->root = s->canvases->len == 0;
        g_object_set_data(G_OBJECT(canvas), "fabrum-layer", GINT_TO_POINTER((int)s->canvases->len + 1));
        gtk_drawing_area_set_draw_func(GTK_DRAWING_AREA(canvas), canvas_draw, s, NULL);
        // input reaches canvases through the host's own controllers
        gtk_widget_set_can_target(canvas, FALSE);
        gtk_widget_set_focusable(canvas, s->canvases->len == 0);
        g_ptr_array_add(s->canvases, canvas);
    }
    return g_ptr_array_index(s->canvases, layer);
}

// Pointer input: the host decides, in the capture phase, whether a press
// goes to an upper canvas layer where it drew something, to a canvas
// under the native widgets (the host's base, or a document's), or on to
// the native widget there.

// The canvas a point of the overlay lands on, if no native widget is
// above it there, with the point in the canvas's coordinates.
static GtkWidget *canvas_under(WindowState *s, double x, double y, double *local_x, double *local_y) {
    for (guint i = 0; s->host_upper && i < s->host_upper->len; i++) {
        unsigned layer = g_array_index(s->host_upper, unsigned, i);
        if (s->host.hit_layer(s->host.ctx, layer, x, y)) {
            *local_x = x;
            *local_y = y;
            return canvas_at(s, layer);
        }
    }
    GtkWidget *picked = gtk_widget_pick(s->overlay, x, y, GTK_PICK_DEFAULT);
    // a document's canvas can't be picked (it isn't targetable): look
    // under the picked fixed for a base canvas there
    while (picked && picked != s->overlay) {
        // GTK 4.14 picks the host's own GtkFixed where no widget is: that is
        // the base canvas's place (later versions pick the overlay)
        if (picked == s->host_fixed) break;
        if (GTK_IS_FIXED(picked)) {
            for (GtkWidget *child = gtk_widget_get_first_child(picked); child; child = gtk_widget_get_next_sibling(child)) {
                if (layer_of(child) >= 0) {
                    graphene_point_t in, out;
                    graphene_point_init(&in, x, y);
                    if (gtk_widget_compute_point(s->overlay, child, &in, &out)) {
                        *local_x = out.x;
                        *local_y = out.y;
                        return child;
                    }
                }
            }
            return NULL;
        }
        if (!GTK_IS_SCROLLED_WINDOW(picked) && !GTK_IS_VIEWPORT(picked) && GTK_IS_WIDGET(picked) && object_of_widget(picked)) return NULL;
        picked = gtk_widget_get_parent(picked);
    }
    // nothing native: the host's base canvas
    *local_x = x;
    *local_y = y;
    return canvas_at(s, 0);
}

static unsigned pointer_modifiers(GtkEventController *controller) {
    GdkModifierType m = gtk_event_controller_get_current_event_state(controller);
    return ((m & GDK_SHIFT_MASK) ? 1u << 8 : 0) |
           ((m & GDK_CONTROL_MASK) ? 1u << 9 : 0) |
           ((m & GDK_ALT_MASK) ? 1u << 10 : 0) |
           ((m & GDK_SUPER_MASK) ? 1u << 11 : 0) |
           ((m & GDK_LOCK_MASK) ? 1u << 12 : 0);
}

static void pressed(GtkGestureClick *gesture, int n, double x, double y, gpointer data) {
    WindowState *s = data;
    if (s->closed) return;
    (void)n;
    (void)data;
    double lx, ly;
    GtkWidget *canvas = canvas_under(s, x, y, &lx, &ly);
    if (!canvas) {
        gtk_gesture_set_state(GTK_GESTURE(gesture), GTK_EVENT_SEQUENCE_DENIED);
        s->captured_layer = -2;
        return;
    }
    gtk_gesture_set_state(GTK_GESTURE(gesture), GTK_EVENT_SEQUENCE_CLAIMED);
    s->captured_layer = layer_of(canvas);
    // a press on drawn content takes keyboard focus from native widgets,
    // as a click on a canvas does
    if (s->captured_layer == 0 && gtk_window_get_focus(s->window) && !gtk_widget_has_focus(canvas_at(s, 0))) gtk_widget_grab_focus(canvas_at(s, 0));
    s->host.mouse(s->host.ctx, s->captured_layer, lx, ly, 1 | pointer_modifiers(GTK_EVENT_CONTROLLER(gesture)), 0, 0);
}

static void released(GtkGestureClick *gesture, int n, double x, double y, gpointer data) {
    WindowState *s = data;
    if (s->closed) return;
    (void)gesture;
    (void)n;
    (void)data;
    if (s->captured_layer < 0) return;
    double lx = x, ly = y;
    GtkWidget *canvas = canvas_at(s, (unsigned)s->captured_layer);
    graphene_point_t in, out;
    graphene_point_init(&in, x, y);
    if (gtk_widget_compute_point(s->overlay, canvas, &in, &out)) {
        lx = out.x;
        ly = out.y;
    }
    s->host.mouse(s->host.ctx, s->captured_layer, lx, ly, pointer_modifiers(GTK_EVENT_CONTROLLER(gesture)), 0, 0);
    s->captured_layer = -2;
}

static void moved(GtkEventControllerMotion *controller, double x, double y, gpointer data) {
    WindowState *s = data;
    if (s->closed) return;
    (void)controller;
    (void)data;
    s->last_x = x;
    s->last_y = y;
    if (s->captured_layer >= 0) {
        GtkWidget *canvas = canvas_at(s, (unsigned)s->captured_layer);
        graphene_point_t in, out;
        graphene_point_init(&in, x, y);
        if (gtk_widget_compute_point(s->overlay, canvas, &in, &out)) s->host.mouse(s->host.ctx, s->captured_layer, out.x, out.y, 1 | pointer_modifiers(GTK_EVENT_CONTROLLER(controller)), 0, 0);
        return;
    }
    s->host.mouse(s->host.ctx, -1, x, y, pointer_modifiers(GTK_EVENT_CONTROLLER(controller)), 0, 0);
}

static void left(GtkEventControllerMotion *controller, gpointer data) {
    WindowState *s = data;
    if (s->closed) return;
    (void)controller;
    (void)data;
    s->host.mouse(s->host.ctx, -1, -1e6, -1e6, pointer_modifiers(GTK_EVENT_CONTROLLER(controller)), 0, 0);
}

static gboolean scrolled_wheel(GtkEventControllerScroll *controller, double dx, double dy, gpointer data) {
    WindowState *s = data;
    if (s->closed) return FALSE;
    (void)data;
    double lx, ly;
    GtkWidget *canvas = canvas_under(s, s->last_x, s->last_y, &lx, &ly);
    if (!canvas) return FALSE;
    GdkEvent *event = gtk_event_controller_get_current_event(GTK_EVENT_CONTROLLER(controller));
    double unit = (event && gdk_scroll_event_get_unit(event) == GDK_SCROLL_UNIT_WHEEL) ? 40 : 1;
    return s->host.mouse(s->host.ctx, layer_of(canvas), lx, ly, pointer_modifiers(GTK_EVENT_CONTROLLER(controller)), dx * unit, dy * unit);
}

// Drawn text input and the input method. A drawn text input has focus when
// the base canvas does and the runtime has a caret for it. Its keys go to
// the input method first (`GtkIMContext` composes and commits), then to the
// runtime as keys.

static bool text_input_focused(WindowState *s, fabrum_gtk_caret *caret) {
    GtkWidget *focus = s->window ? gtk_window_get_focus(s->window) : NULL;
    return focus && layer_of(focus) == 0 && s->host.input_caret(s->host.ctx, caret);
}

// Tells the input method where the caret is, so candidate windows open
// beside it, and drops a session whose text changed under it.
static void update_im_caret(WindowState *s) {
    fabrum_gtk_caret caret;
    if (!s->im || !text_input_focused(s, &caret)) return;
    // a session belongs to one text input and one version of its text
    if (caret.generation != s->im_generation || caret.target != s->im_target) {
        s->im_generation = caret.generation;
        s->im_target = caret.target;
        gtk_im_context_reset(s->im);
    }
    GtkWidget *base = canvas_at(s, 0);
    graphene_point_t in, out;
    graphene_point_init(&in, caret.x, caret.y);
    out = in;
    if (caret.layer != 0 && !gtk_widget_compute_point(canvas_at(s, caret.layer), base, &in, &out)) return;
    GdkRectangle rect = { (int)out.x, (int)out.y, 1, (int)caret.height };
    gtk_im_context_set_cursor_location(s->im, &rect);
}

static void sync_im_focus(WindowState *s) {
    if (!s->im || !s->window) return;
    GtkWidget *focus = gtk_window_get_focus(s->window);
    bool want = focus && layer_of(focus) == 0 && gtk_window_is_active(s->window);
    if (want && !s->im_focused) {
        gtk_im_context_focus_in(s->im);
        s->im_focused = true;
        update_im_caret(s);
    } else if (!want && s->im_focused) {
        gtk_im_context_reset(s->im);
        gtk_im_context_focus_out(s->im);
        s->im_focused = false;
    }
    // releases that happen while the window is not listening do not come
    if (!want) s->held_count = 0;
}

static void focus_moved(GObject *window, GParamSpec *pspec, gpointer data) {
    (void)window;
    (void)pspec;
    sync_im_focus(data);
}

static void im_commit(GtkIMContext *im, const char *text, gpointer data) {
    WindowState *s = data;
    (void)im;
    if (s->closed) return;
    s->host.text(s->host.ctx, 0, text, strlen(text), -1, -1);
    update_im_caret(s);
}

static void im_preedit_changed(GtkIMContext *im, gpointer data) {
    WindowState *s = data;
    if (s->closed) return;
    char *text = NULL;
    int cursor = 0;
    gtk_im_context_get_preedit_string(im, &text, NULL, &cursor);
    int cursor_bytes = -1;
    if (text && cursor >= 0 && cursor <= g_utf8_strlen(text, -1)) cursor_bytes = (int)(g_utf8_offset_to_pointer(text, cursor) - text);
    s->host.text(s->host.ctx, 1, text ? text : "", text ? strlen(text) : 0, cursor_bytes, cursor_bytes);
    g_free(text);
    update_im_caret(s);
}

static unsigned key_modifiers(GdkModifierType m) {
    return ((m & GDK_SHIFT_MASK) ? 1u : 0) | ((m & GDK_CONTROL_MASK) ? 2u : 0) | ((m & GDK_ALT_MASK) ? 4u : 0) |
           ((m & GDK_SUPER_MASK) ? 8u : 0) | ((m & GDK_LOCK_MASK) ? 16u : 0);
}

// A key while drawn content has focus: to the input method when a text
// input is there, then to the runtime.
static gboolean canvas_key(WindowState *s, GtkEventController *controller, guint keyval, guint keycode, GdkModifierType state, bool released) {
    fabrum_gtk_caret caret;
    if (s->im && text_input_focused(s, &caret)) {
        GdkEvent *event = gtk_event_controller_get_current_event(controller);
        update_im_caret(s);
        if (event && gtk_im_context_filter_keypress(s->im, event)) return TRUE;
    }
    int phase = 0;
    unsigned held = 0;
    while (held < s->held_count && s->held_keys[held] != keycode) held++;
    if (released) {
        phase = 2;
        if (held < s->held_count) s->held_keys[held] = s->held_keys[--s->held_count];
    } else if (held < s->held_count) {
        phase = 1;
    } else if (s->held_count < G_N_ELEMENTS(s->held_keys)) {
        s->held_keys[s->held_count++] = keycode;
    }
    char text[8] = "";
    size_t len = 0;
    gunichar typed = gdk_keyval_to_unicode(keyval);
    if (!released && typed >= 0x20 && typed != 0x7f && !(state & (GDK_CONTROL_MASK | GDK_ALT_MASK | GDK_SUPER_MASK))) len = (size_t)g_unichar_to_utf8(typed, text);
    return s->host.key(s->host.ctx, keyval, gdk_keyval_to_unicode(gdk_keyval_to_lower(keyval)), keycode, phase, key_modifiers(state), text, len);
}

// Keys: fabrum owns the Tab order, and keys while drawn content has focus
// go to the runtime, which clicks the focused drawn element on Space and
// Return.
static gboolean key_pressed(GtkEventControllerKey *controller, guint keyval, guint keycode, GdkModifierType state, gpointer data) {
    WindowState *s = data;
    if (s->closed) return FALSE;
    if (keyval == GDK_KEY_Tab || keyval == GDK_KEY_ISO_Left_Tab || keyval == GDK_KEY_KP_Tab) {
        s->host.tab(s->host.ctx, keyval != GDK_KEY_ISO_Left_Tab && !(state & GDK_SHIFT_MASK));
        return TRUE;
    }
    GtkWidget *focus = gtk_window_get_focus(s->window);
    if (focus && layer_of(focus) == 0) return canvas_key(s, GTK_EVENT_CONTROLLER(controller), keyval, keycode, state, false);
    return FALSE;
}

static void key_released(GtkEventControllerKey *controller, guint keyval, guint keycode, GdkModifierType state, gpointer data) {
    WindowState *s = data;
    if (s->closed) return;
    GtkWidget *focus = gtk_window_get_focus(s->window);
    if (focus && layer_of(focus) == 0 && keyval != GDK_KEY_Tab && keyval != GDK_KEY_ISO_Left_Tab) canvas_key(s, GTK_EVENT_CONTROLLER(controller), keyval, keycode, state, true);
}

// Bubble after native controls, so text views and focused buttons consume
// Return before a drawn default is considered.
static gboolean return_pressed(GtkEventControllerKey *controller, guint keyval, guint keycode, GdkModifierType state, gpointer data) {
    WindowState *s = data;
    if (s->closed) return FALSE;
    (void)controller;
    (void)keycode;
    (void)data;
    if ((keyval == GDK_KEY_Return || keyval == GDK_KEY_KP_Enter) &&
        !(state & (GDK_SHIFT_MASK | GDK_CONTROL_MASK | GDK_ALT_MASK | GDK_SUPER_MASK))) return s->host.enter(s->host.ctx);
    return FALSE;
}

// The window

static gboolean close_requested(GtkWindow *w, gpointer data) {
    WindowState *s = data;
    (void)w;
    (void)data;
    if (quitting) return FALSE;
    // closing the window is quitting: there is one window
    if (s->host.should_close(s->host.ctx, 0)) { s->host.will_terminate(s->host.ctx); if (application) g_application_quit(G_APPLICATION(application)); }
    return TRUE;
}

// The window is gone (`fabrum_gtk_close_now`): no frames after it.
static void window_destroyed(GtkWidget *w, gpointer data) {
    WindowState *s = data;
    (void)w;
    (void)data;
    s->overlay = NULL;
    s->window = NULL;
    if (s->im) {
        g_signal_handlers_disconnect_by_data(s->im, s);
        g_clear_object(&s->im);
    }
}

static void activate(GtkApplication *app, gpointer data) {
    WindowState *s = data;
    (void)data;
    s->window = GTK_WINDOW(gtk_application_window_new(app));
    gtk_widget_insert_action_group(GTK_WIDGET(s->window), "win", G_ACTION_GROUP(s->actions));
    gtk_application_window_set_show_menubar(GTK_APPLICATION_WINDOW(s->window), FALSE);
    gtk_window_set_title(s->window, s->title_copy);
    gtk_window_set_decorated(s->window, !s->options_copy.borderless);
    gtk_window_set_default_size(s->window, (int)s->options_copy.width, (int)s->options_copy.height);
    gtk_widget_set_size_request(GTK_WIDGET(s->window), (int)s->options_copy.min_width, (int)s->options_copy.min_height);
    g_signal_connect(s->window, "close-request", G_CALLBACK(close_requested), s);
    g_signal_connect(s->window, "destroy", G_CALLBACK(window_destroyed), s);

    s->overlay = gtk_overlay_new();
    GtkWidget *base = canvas_at(s, 0);
    gtk_widget_set_hexpand(base, TRUE);
    gtk_widget_set_vexpand(base, TRUE);
    g_signal_connect(base, "resize", G_CALLBACK(base_resized), s);
    gtk_overlay_set_child(GTK_OVERLAY(s->overlay), base);
    gtk_overlay_add_overlay(GTK_OVERLAY(s->overlay), s->host_fixed);
    gtk_widget_set_halign(s->host_fixed, GTK_ALIGN_FILL);
    gtk_widget_set_valign(s->host_fixed, GTK_ALIGN_FILL);
    GtkWidget *box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0);
    gtk_box_append(GTK_BOX(box), gtk_popover_menu_bar_new_from_model(G_MENU_MODEL(s->menubar)));
    gtk_box_append(GTK_BOX(box), s->overlay);
    gtk_window_set_child(s->window, box);
    // Providers are attached to this window's own contexts, never the display.
    if (s->options_copy.transparent || s->options_copy.shadowless) {
        GtkCssProvider *css = gtk_css_provider_new();
        const char *rules = s->options_copy.transparent
            ? "* { background-color: transparent; background-image: none; }"
            : "* { box-shadow: none; }";
        gtk_css_provider_load_from_string(css, rules);
        GtkWidget *targets[] = { GTK_WIDGET(s->window), box, s->overlay, s->host_fixed };
        for (unsigned i = 0; i < G_N_ELEMENTS(targets); i++)
            gtk_style_context_add_provider(gtk_widget_get_style_context(targets[i]), GTK_STYLE_PROVIDER(css), GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
        g_object_unref(css);
    }
    if (s->options_copy.passthrough) {
        gtk_widget_realize(GTK_WIDGET(s->window));
        cairo_region_t *empty = cairo_region_create();
        gdk_surface_set_input_region(gtk_native_get_surface(GTK_NATIVE(s->window)), empty);
        cairo_region_destroy(empty);
    }

    GtkGesture *click = gtk_gesture_click_new();
    gtk_event_controller_set_propagation_phase(GTK_EVENT_CONTROLLER(click), GTK_PHASE_CAPTURE);
    g_signal_connect(click, "pressed", G_CALLBACK(pressed), s);
    g_signal_connect(click, "released", G_CALLBACK(released), s);
    gtk_widget_add_controller(s->overlay, GTK_EVENT_CONTROLLER(click));
    GtkEventController *motion = gtk_event_controller_motion_new();
    gtk_event_controller_set_propagation_phase(motion, GTK_PHASE_CAPTURE);
    g_signal_connect(motion, "motion", G_CALLBACK(moved), s);
    g_signal_connect(motion, "leave", G_CALLBACK(left), s);
    gtk_widget_add_controller(s->overlay, motion);
    GtkEventController *scroll = gtk_event_controller_scroll_new(GTK_EVENT_CONTROLLER_SCROLL_BOTH_AXES);
    gtk_event_controller_set_propagation_phase(scroll, GTK_PHASE_CAPTURE);
    g_signal_connect(scroll, "scroll", G_CALLBACK(scrolled_wheel), s);
    gtk_widget_add_controller(s->overlay, scroll);
    GtkEventController *keys = gtk_event_controller_key_new();
    gtk_event_controller_set_propagation_phase(keys, GTK_PHASE_CAPTURE);
    g_signal_connect(keys, "key-pressed", G_CALLBACK(key_pressed), s);
    g_signal_connect(keys, "key-released", G_CALLBACK(key_released), s);
    s->im = gtk_im_multicontext_new();
    gtk_im_context_set_client_widget(s->im, base);
    g_signal_connect(s->im, "commit", G_CALLBACK(im_commit), s);
    g_signal_connect(s->im, "preedit-changed", G_CALLBACK(im_preedit_changed), s);
    g_signal_connect(s->window, "notify::focus-widget", G_CALLBACK(focus_moved), s);
    g_signal_connect(s->window, "notify::is-active", G_CALLBACK(focus_moved), s);
    gtk_widget_add_controller(GTK_WIDGET(s->window), keys);
    GtkEventController *returns = gtk_event_controller_key_new();
    gtk_event_controller_set_propagation_phase(returns, GTK_PHASE_BUBBLE);
    g_signal_connect(returns, "key-pressed", G_CALLBACK(return_pressed), s);
    gtk_widget_add_controller(GTK_WIDGET(s->window), returns);

    if (s->options_copy.dark) g_object_set(gtk_settings_get_default(), "gtk-application-prefer-dark-theme", TRUE, NULL);
    if (s->options_copy.visible) gtk_window_present(s->window);
    // the first frame, once the base canvas has its size
}

// Makes what native objects need before the window exists: the host and
// the canvases, since views are reconciled from the first frame on.
static void prepare(WindowState *s) {
    // the runtime reads the theme, and may make widgets, before `run`
    if (!gtk_is_initialized()) gtk_init();
    if (!s->canvases) s->canvases = g_ptr_array_new();
    if (!s->host_fixed) s->host_fixed = gtk_fixed_new();
    if (!s->host_upper) s->host_upper = g_array_new(FALSE, FALSE, sizeof(unsigned));
    if (!s->menubar) s->menubar = g_menu_new();
}

int fabrum_gtk_prepare_policy(bool transparent, bool passthrough) {
    if (!gtk_init_check()) return 1;
    GdkDisplay *display = gdk_display_get_default();
    if (!display) return 1;
    if (transparent && (!gdk_display_is_rgba(display) || !gdk_display_is_composited(display))) return 2;
    if (passthrough && !gdk_display_supports_input_shapes(display)) return 3;
    return 0;
}

// Native contexts retain the hidden window through outstanding callbacks.
// Runtime teardown releases its ownership; the last callback reclaims the state.
void *fabrum_gtk_window_create(fabrum_gtk_options options, fabrum_gtk_host host) {
    WindowState *s = g_new0(WindowState, 1);
    atomic_init(&s->references, 1);
    s->actions = g_simple_action_group_new();
    s->host = host;
    s->options_copy = options;
    s->title_copy = g_strdup(options.title);
    s->captured_layer = -2;
    prepare(s);
    g_object_ref_sink(s->host_fixed);
    if (!windows) windows = g_ptr_array_new();
    g_ptr_array_add(windows, s);
    return s;
}
void fabrum_gtk_present(WindowState *s) {
    if (s->closed) return;
    s->options_copy.visible = true;
    if (s->window) gtk_window_present(s->window);
    else if (application) activate(application, s);
}
void fabrum_gtk_hide(WindowState *s) {
    s->options_copy.visible = false;
    if (s->window) gtk_widget_set_visible(GTK_WIDGET(s->window), FALSE);
}
size_t fabrum_gtk_describe_window(WindowState *s, char *out, size_t cap) {
    if (!cap) return 0;
    int n = g_snprintf(out, cap, "visible=%d decorated=%d transparent=%d passthrough=%d input_shapes=%d shadowless=%d",
        s->window && gtk_widget_get_visible(GTK_WIDGET(s->window)),
        s->window ? gtk_window_get_decorated(s->window) : !s->options_copy.borderless,
        s->options_copy.transparent, s->options_copy.passthrough,
        gdk_display_supports_input_shapes(gdk_display_get_default()), s->options_copy.shadowless);
    return MIN((size_t)MAX(n, 0), cap - 1);
}
static void activate_all(GtkApplication *app, gpointer data) {
    (void)data;
    g_application_hold(G_APPLICATION(app));
    for (guint i = 0; windows && i < windows->len; i++) {
        WindowState *s = g_ptr_array_index(windows, i);
        if (s->options_copy.visible) fabrum_gtk_present(s);
    }
}
void fabrum_gtk_run(void) {
    application = gtk_application_new("org.fabrum.app", G_APPLICATION_NON_UNIQUE);
    g_signal_connect(application, "activate", G_CALLBACK(activate_all), NULL);
    int status = g_application_run(G_APPLICATION(application), 0, NULL);
    exit(status);
}
void fabrum_gtk_quit(void) {
    for (guint i = 0; windows && i < windows->len; i++) {
        WindowState *s = g_ptr_array_index(windows, i);
        if (!s->closed) { if (s->host.should_close(s->host.ctx, 1)) { s->host.will_terminate(s->host.ctx); g_application_quit(G_APPLICATION(application)); } return; }
    }
}
void fabrum_gtk_quit_now(void) {
    quitting = true;
    if (application) g_application_quit(G_APPLICATION(application));
}
static void cancel_dialogs(WindowState *s);
void fabrum_gtk_close_now(WindowState *s) {
    s->closed = true;
    fabrum_gtk_cancel_frame(s);
    cancel_dialogs(s);
    atomic_store(&s->frame_requested, false);
    if (s->window) gtk_widget_set_visible(GTK_WIDGET(s->window), FALSE);
}

// Services: dialogs, the popup menu, the file chooser, the clipboard.

static void message_timeout(gpointer data) {
    g_cancellable_cancel(G_CANCELLABLE(data));
    g_object_unref(data);
}

void fabrum_gtk_message(WindowState *s, const char *title, size_t title_len, const char *text, size_t text_len, int kind, unsigned timeout_ms) {
    (void)kind;
    char *t = g_strndup(title, title_len);
    char *d = g_strndup(text, text_len);
    GtkAlertDialog *dialog = gtk_alert_dialog_new("%s", t);
    gtk_alert_dialog_set_detail(dialog, d);
    const char *buttons[] = {"OK", NULL};
    gtk_alert_dialog_set_buttons(dialog, buttons);
    GCancellable *cancel = g_cancellable_new();
    gtk_alert_dialog_choose(dialog, s->window, cancel, NULL, NULL);
    if (timeout_ms > 0) g_timeout_add_once(timeout_ms, message_timeout, g_object_ref(cancel));
    g_object_unref(cancel);
    g_object_unref(dialog);
    g_free(t);
    g_free(d);
}

struct PendingChoice {
    WindowState *owner;
    fabrum_gtk_index_callback done;
    void *ctx;
    bool answered;
    GCancellable *cancel;
    GtkAlertDialog *dialog;
};

static void confirm_done(GObject *source, GAsyncResult *result, gpointer data) {
    WindowState *s = ((PendingChoice *)data)->owner;
    PendingChoice *pending = data;
    GError *error = NULL;
    int index = gtk_alert_dialog_choose_finish(GTK_ALERT_DIALOG(source), result, &error);
    if (error) g_error_free(error);
    if (s->pending_confirm == pending) s->pending_confirm = NULL;
    if (!pending->answered) pending->done(pending->ctx, error ? -1 : index);
    g_object_unref(pending->cancel);
    if (pending->owner) fabrum_gtk_window_release(pending->owner);
    g_free(pending);
}

// Asks with up to three buttons, the one at `default_index` answering
// Return, and calls `done` with the index pressed, or -1 if dismissed.
void fabrum_gtk_confirm(WindowState *s, const char *title, size_t title_len, const char *text, size_t text_len, const char *const *buttons, const size_t *lengths, size_t count,
                        size_t default_index, int kind, fabrum_gtk_index_callback done, void *ctx) {
    (void)kind;
    char *t = g_strndup(title, title_len);
    char *d = g_strndup(text, text_len);
    GtkAlertDialog *dialog = gtk_alert_dialog_new("%s", t);
    gtk_alert_dialog_set_detail(dialog, d);
    const char *labels[4] = {NULL, NULL, NULL, NULL};
    char *owned[3] = {NULL, NULL, NULL};
    for (size_t i = 0; i < count && i < 3; i++) labels[i] = owned[i] = g_strndup(buttons[i], lengths[i]);
    gtk_alert_dialog_set_buttons(dialog, labels);
    gtk_alert_dialog_set_default_button(dialog, (int)default_index);
    PendingChoice *pending = g_new0(PendingChoice, 1);
    pending->owner = retain_window(s);
    pending->done = done;
    pending->ctx = ctx;
    pending->cancel = g_cancellable_new();
    pending->dialog = dialog;
    if (s->pending_confirm) g_cancellable_cancel(s->pending_confirm->cancel);
    s->pending_confirm = pending;
    gtk_alert_dialog_choose(dialog, s->window, pending->cancel, confirm_done, pending);
    g_object_unref(dialog);
    for (size_t i = 0; i < 3; i++) g_free(owned[i]);
    g_free(t);
    g_free(d);
}

// The popup menu being shown, answering once.
struct Popup {
    WindowState *owner;
    fabrum_gtk_index_callback done;
    void *ctx;
    bool answered;
    guint show_source, free_source;
    GtkWidget *popover;
    GSimpleActionGroup *actions;
};

static void popup_answer(Popup *p, long index) {
    WindowState *s = p->owner;
    if (p->answered) return;
    p->answered = true;
    if (s->popup == p) s->popup = NULL;
    p->done(p->ctx, index);
}

static void popup_chosen(GSimpleAction *action, GVariant *parameter, gpointer data) {
    (void)parameter;
    const char *name = g_action_get_name(G_ACTION(action));
    popup_answer(data, strtol(name + 1, NULL, 10));
}

static gboolean popup_free(gpointer data) {
    Popup *p = data;
    if (p->show_source) g_source_remove(p->show_source);
    g_signal_handlers_disconnect_by_data(p->popover, p);
    popup_answer(p, -1);
    if (gtk_widget_get_parent(p->popover)) gtk_widget_unparent(p->popover);
    g_object_unref(p->popover);
    g_object_unref(p->actions);
    fabrum_gtk_window_release(p->owner);
    g_free(p);
    return G_SOURCE_REMOVE;
}

static void popup_closed(GtkPopover *popover, gpointer data) {
    (void)popover;
    // the chosen item's action comes after the menu closes: give it a turn
    Popup *p = data;
    if (!p->free_source) p->free_source = g_idle_add(popup_free, data);
}

static GMenu *build_popup(Popup *p, const fabrum_gtk_menu_item *items, size_t count, size_t *index, unsigned depth) {
    GMenu *menu = g_menu_new();
    GMenu *section = g_menu_new();
    char *section_label = NULL;
    while (*index < count) {
        const fabrum_gtk_menu_item *item = &items[*index];
        if (item->depth < depth) break;
        (*index)++;
        char *title = g_strndup(item->title, item->title_len);
        switch (item->kind) {
        case 1: // header: a labelled section follows
            if (g_menu_model_get_n_items(G_MENU_MODEL(section)) > 0 || section_label) {
                g_menu_append_section(menu, section_label, G_MENU_MODEL(section));
                g_object_unref(section);
                section = g_menu_new();
            }
            g_free(section_label);
            section_label = g_strdup(title);
            break;
        case 2: // separator: a new section
            g_menu_append_section(menu, section_label, G_MENU_MODEL(section));
            g_object_unref(section);
            section = g_menu_new();
            g_free(section_label);
            section_label = NULL;
            break;
        case 3: { // submenu: the items one deeper follow
            GMenu *sub = build_popup(p, items, count, index, depth + 1);
            g_menu_append_submenu(section, title, G_MENU_MODEL(sub));
            g_object_unref(sub);
            break;
        }
        default: {
            char *name = g_strdup_printf("i%ld", item->id);
            GSimpleAction *action = g_simple_action_new(name, NULL);
            g_simple_action_set_enabled(action, item->enabled);
            g_signal_connect(action, "activate", G_CALLBACK(popup_chosen), p);
            g_action_map_add_action(G_ACTION_MAP(p->actions), G_ACTION(action));
            char *detailed = g_strdup_printf("popup.%s", name);
            g_menu_append(section, title, detailed);
            g_free(detailed);
            g_free(name);
            g_object_unref(action);
        }
        }
        g_free(title);
    }
    g_menu_append_section(menu, section_label, G_MENU_MODEL(section));
    g_object_unref(section);
    g_free(section_label);
    return menu;
}

static gboolean popup_show(gpointer data) {
    WindowState *s = ((Popup *)data)->owner;
    Popup *p = data;
    p->show_source = 0;
    if (s->popup != p || s->closed) { popup_closed(NULL, p); return G_SOURCE_REMOVE; }
    gtk_popover_popup(GTK_POPOVER(p->popover));
    return G_SOURCE_REMOVE;
}

// Shows a popover menu with its top left at (x, y) of the content, and
// calls `done` with the id of the item chosen, or -1 if dismissed; it
// opens from the next turn of the loop.
void fabrum_gtk_popup_menu(WindowState *s, const fabrum_gtk_menu_item *items, size_t count, double x, double y, fabrum_gtk_index_callback done, void *ctx) {
    prepare(s);
    Popup *p = g_new0(Popup, 1);
    p->owner = retain_window(s);
    p->done = done;
    p->ctx = ctx;
    p->actions = g_simple_action_group_new();
    size_t index = 0;
    GMenu *model = build_popup(p, items, count, &index, 0);
    p->popover = gtk_popover_menu_new_from_model(G_MENU_MODEL(model));
    g_object_unref(model);
    gtk_widget_insert_action_group(p->popover, "popup", G_ACTION_GROUP(p->actions));
    g_object_ref_sink(p->popover);
    gtk_widget_set_parent(p->popover, s->host_fixed);
    GdkRectangle at = {(int)x, (int)y, 1, 1};
    gtk_popover_set_pointing_to(GTK_POPOVER(p->popover), &at);
    gtk_popover_set_has_arrow(GTK_POPOVER(p->popover), FALSE);
    gtk_popover_set_position(GTK_POPOVER(p->popover), GTK_POS_BOTTOM);
    g_signal_connect(p->popover, "closed", G_CALLBACK(popup_closed), p);
    if (s->popup) { Popup *old = s->popup; popup_answer(old, -1); gtk_popover_popdown(GTK_POPOVER(old->popover)); popup_closed(NULL, old); }
    s->popup = p;
    p->show_source = g_idle_add(popup_show, p);
}

// The file chooser being shown, if any.
struct PendingFile {
    WindowState *owner;
    fabrum_gtk_text_callback done;
    void *ctx;
    bool answered;
    bool directory;
    GCancellable *cancel;
};

static void file_done(GObject *source, GAsyncResult *result, gpointer data) {
    WindowState *s = ((PendingFile *)data)->owner;
    PendingFile *pending = data;
    GError *error = NULL;
    GFile *file = pending->directory ? gtk_file_dialog_select_folder_finish(GTK_FILE_DIALOG(source), result, &error)
                                     : gtk_file_dialog_open_finish(GTK_FILE_DIALOG(source), result, &error);
    if (error) g_error_free(error);
    if (s->pending_file == pending) s->pending_file = NULL;
    if (!pending->answered) {
        char *path = file ? g_file_get_path(file) : NULL;
        pending->done(pending->ctx, path, path ? strlen(path) : 0);
        g_free(path);
    }
    if (file) g_object_unref(file);
    g_object_unref(pending->cancel);
    if (pending->owner) fabrum_gtk_window_release(pending->owner);
    g_free(pending);
}

// Shows a chooser for one existing file with `extensions` (or any), or for
// one directory if `directory`, and calls `done` with its path, or NULL if
// cancelled.
void fabrum_gtk_open_file(WindowState *s, const char *message, size_t message_len, const char *const *extensions, const size_t *lengths, size_t count,
                          bool directory, fabrum_gtk_text_callback done, void *ctx) {
    GtkFileDialog *dialog = gtk_file_dialog_new();
    char *title = g_strndup(message, message_len);
    gtk_file_dialog_set_title(dialog, title);
    g_free(title);
    if (!directory && count > 0) {
        GtkFileFilter *filter = gtk_file_filter_new();
        gtk_file_filter_set_name(filter, "Supported files");
        for (size_t i = 0; i < count; i++) {
            char *suffix = g_strndup(extensions[i], lengths[i]);
            gtk_file_filter_add_suffix(filter, suffix);
            g_free(suffix);
        }
        GListStore *filters = g_list_store_new(GTK_TYPE_FILE_FILTER);
        g_list_store_append(filters, filter);
        gtk_file_dialog_set_filters(dialog, G_LIST_MODEL(filters));
        gtk_file_dialog_set_default_filter(dialog, filter);
        g_object_unref(filters);
        g_object_unref(filter);
    }
    if (s->pending_file) {
        s->pending_file->answered = true;
        s->pending_file->done(s->pending_file->ctx, NULL, 0);
        g_cancellable_cancel(s->pending_file->cancel);
    }
    PendingFile *pending = g_new0(PendingFile, 1);
    pending->owner = retain_window(s);
    pending->done = done;
    pending->ctx = ctx;
    pending->directory = directory;
    pending->cancel = g_cancellable_new();
    s->pending_file = pending;
    if (directory)
        gtk_file_dialog_select_folder(dialog, s->window, pending->cancel, file_done, pending);
    else
        gtk_file_dialog_open(dialog, s->window, pending->cancel, file_done, pending);
    g_object_unref(dialog);
}

static void cancel_dialogs(WindowState *s) {
    if (s->pending_confirm) g_cancellable_cancel(s->pending_confirm->cancel);
    if (s->pending_file) g_cancellable_cancel(s->pending_file->cancel);
    if (s->popup) { Popup *p = s->popup; popup_answer(p, -1); gtk_popover_popdown(GTK_POPOVER(p->popover)); popup_closed(NULL, p); }
}

static GdkClipboard *clipboard(void) {
    if (!gtk_is_initialized()) gtk_init();
    return gdk_display_get_clipboard(gdk_display_get_default());
}

void fabrum_gtk_write_clipboard(const char *bytes, size_t len) {
    char *text = g_strndup(bytes, len);
    gdk_clipboard_set_text(clipboard(), text);
    g_free(text);
}

typedef struct {
    WindowState *owner;
    fabrum_gtk_text_callback done;
    void *ctx;
} PendingRead;

static void clipboard_read(GObject *source, GAsyncResult *result, gpointer data) {
    PendingRead *pending = data;
    char *text = gdk_clipboard_read_text_finish(GDK_CLIPBOARD(source), result, NULL);
    pending->done(pending->ctx, text, text ? strlen(text) : 0);
    g_free(text);
    if (pending->owner) fabrum_gtk_window_release(pending->owner);
    g_free(pending);
}

// Reads the clipboard's text, asynchronously, and calls `done` with it
// (NULL for none).
void fabrum_gtk_read_clipboard(fabrum_gtk_text_callback done, void *ctx) {
    PendingRead *pending = g_new0(PendingRead, 1);
    pending->done = done;
    pending->ctx = ctx;
    gdk_clipboard_read_text_async(clipboard(), NULL, clipboard_read, pending);
}

// Native objects

static void clicked(GtkButton *button, gpointer data) {
    WindowState *s = object_of(data)->owner;
    (void)button;
    report(s, object_of(data)->id, EVENT_ACTIVATE, 0, NULL);
}

static void toggled(GtkCheckButton *button, gpointer data) {
    WindowState *s = object_of(data)->owner;
    report(s, object_of(data)->id, EVENT_TOGGLE, gtk_check_button_get_active(button), NULL);
}

static void switched(GObject *sw, GParamSpec *spec, gpointer data) {
    WindowState *s = object_of(data)->owner;
    (void)spec;
    report(s, object_of(data)->id, EVENT_TOGGLE, gtk_switch_get_active(GTK_SWITCH(sw)), NULL);
}

static void value_changed(GtkRange *range, gpointer data) {
    WindowState *s = object_of(data)->owner;
    report(s, object_of(data)->id, EVENT_NUMBER, gtk_range_get_value(range), NULL);
}

static void spin_changed(GtkSpinButton *spin, gpointer data) {
    WindowState *s = object_of(data)->owner;
    report(s, object_of(data)->id, EVENT_NUMBER, gtk_spin_button_get_value(spin), NULL);
}

static void entry_changed(GtkEditable *editable, gpointer data) {
    WindowState *s = object_of(data)->owner;
    Object *object = data;
    // the pre-edit isn't the field's text yet
    if (object->composing) return;
    report(s, object->id, EVENT_TEXT, 0, gtk_editable_get_text(editable));
}

static void entry_activated(GtkEntry *entry, gpointer data) {
    WindowState *s = object_of(data)->owner;
    (void)entry;
    report(s, object_of(data)->id, EVENT_SUBMIT, 0, NULL);
}

// GtkText and GtkTextView tell of their pre-edit (an input method's
// composition): while one is up, writes are held and changes aren't
// reported; its end reports the text and the end of the composition.
static void preedit_changed(GtkWidget *text, const char *preedit, gpointer data) {
    WindowState *s = object_of(data)->owner;
    Object *object = data;
    bool composing = preedit && *preedit;
    if (object->composing && !composing) {
        object->composing = false;
        if (GTK_IS_TEXT_VIEW(text)) {
            GtkTextBuffer *buffer = gtk_text_view_get_buffer(GTK_TEXT_VIEW(text));
            GtkTextIter start, end;
            gtk_text_buffer_get_bounds(buffer, &start, &end);
            char *all = gtk_text_buffer_get_text(buffer, &start, &end, FALSE);
            report(s, object->id, EVENT_TEXT, 0, all);
            g_free(all);
        } else {
            report(s, object->id, EVENT_TEXT, 0, gtk_editable_get_text(GTK_EDITABLE(object->widget)));
        }
        report(s, object->id, EVENT_COMPOSITION_END, 0, NULL);
    }
    object->composing = composing;
}

static void buffer_changed(GtkTextBuffer *buffer, gpointer data) {
    WindowState *s = object_of(data)->owner;
    Object *object = data;
    if (object->composing) return;
    GtkTextIter start, end;
    gtk_text_buffer_get_bounds(buffer, &start, &end);
    char *all = gtk_text_buffer_get_text(buffer, &start, &end, FALSE);
    report(s, object->id, EVENT_TEXT, 0, all);
    g_free(all);
}

static void focus_changed(GObject *widget, GParamSpec *spec, gpointer data) {
    WindowState *s = object_of(data)->owner;
    (void)spec;
    if (gtk_widget_has_focus(GTK_WIDGET(widget))) report(s, object_of(data)->id, EVENT_FOCUS, 1, NULL);
}

static void selected_changed(GObject *dropdown, GParamSpec *spec, gpointer data) {
    WindowState *s = object_of(data)->owner;
    (void)spec;
    guint selected = gtk_drop_down_get_selected(GTK_DROP_DOWN(dropdown));
    if (selected != GTK_INVALID_LIST_POSITION) report(s, object_of(data)->id, EVENT_SELECT, selected, NULL);
}

static void radio_toggled(GtkCheckButton *button, gpointer data) {
    WindowState *s = object_of(data)->owner;
    if (!gtk_check_button_get_active(button)) return;
    int index = 0;
    for (GtkWidget *child = gtk_widget_get_first_child(object_of(data)->inner); child; child = gtk_widget_get_next_sibling(child), index++) {
        if (child == GTK_WIDGET(button)) report(s, object_of(data)->id, EVENT_SELECT, index, NULL);
    }
}

static void menu_activated(GSimpleAction *action, GVariant *parameter, gpointer data) {
    WindowState *s = object_of(data)->owner;
    (void)action;
    (void)parameter;
    report(s, object_of(data)->id, EVENT_ACTIVATE, 0, NULL);
}

static void scrolled_to(GtkAdjustment *adjustment, gpointer data) {
    WindowState *s = object_of(data)->owner;
    if (s->closed) return;
    (void)adjustment;
    Object *object = data;
    GtkScrolledWindow *sw = GTK_SCROLLED_WINDOW(object->widget);
    s->host.scroll(s->host.ctx, object->id, gtk_adjustment_get_value(gtk_scrolled_window_get_hadjustment(sw)), gtk_adjustment_get_value(gtk_scrolled_window_get_vadjustment(sw)));
}

static void watch_focus(GtkWidget *widget, Object *object) {
    g_signal_connect(widget, "notify::has-focus", G_CALLBACK(focus_changed), object);
}

static void connect_entry(Object *object, GtkWidget *entry) {
    g_signal_connect(entry, "changed", G_CALLBACK(entry_changed), object);
    if (GTK_IS_ENTRY(entry)) g_signal_connect(entry, "activate", G_CALLBACK(entry_activated), object);
    if (GTK_IS_SEARCH_ENTRY(entry)) g_signal_connect(entry, "activate", G_CALLBACK(entry_activated), object);
    GtkWidget *text = GTK_WIDGET(gtk_editable_get_delegate(GTK_EDITABLE(entry)));
    if (text && GTK_IS_TEXT(text)) {
        g_signal_connect(text, "preedit-changed", G_CALLBACK(preedit_changed), object);
        watch_focus(text, object);
    } else {
        watch_focus(entry, object);
    }
}

// Every object made and not destroyed, for automation that looks for
// alerts and menu items.

void *fabrum_gtk_create(WindowState *s, int kind, uint64_t element) {
    prepare(s);
    if (!s->all_objects) s->all_objects = g_ptr_array_new();
    Object *object = g_new0(Object, 1);
    object->owner = retain_window(s);
    object->kind = kind;
    object->id = element;
    g_ptr_array_add(s->all_objects, object);
    GtkWidget *w = NULL;
    switch (kind) {
    case KIND_BUTTON:
        w = gtk_button_new_with_label("");
        g_signal_connect(w, "clicked", G_CALLBACK(clicked), object);
        watch_focus(w, object);
        break;
    case KIND_CHECKBOX:
        w = gtk_check_button_new_with_label("");
        g_signal_connect(w, "toggled", G_CALLBACK(toggled), object);
        watch_focus(w, object);
        break;
    case KIND_SWITCH:
        w = gtk_switch_new();
        g_signal_connect(w, "notify::active", G_CALLBACK(switched), object);
        watch_focus(w, object);
        break;
    case KIND_SLIDER:
        w = gtk_scale_new_with_range(GTK_ORIENTATION_HORIZONTAL, 0, 1, 0.01);
        gtk_scale_set_draw_value(GTK_SCALE(w), FALSE);
        gtk_widget_set_size_request(w, 96, -1);
        g_signal_connect(w, "value-changed", G_CALLBACK(value_changed), object);
        watch_focus(w, object);
        break;
    case KIND_TEXT_FIELD:
        w = gtk_entry_new();
        connect_entry(object, w);
        break;
    case KIND_SEARCH_FIELD:
        w = gtk_search_entry_new();
        connect_entry(object, w);
        break;
    case KIND_SECURE_FIELD:
        w = gtk_password_entry_new();
        gtk_password_entry_set_show_peek_icon(GTK_PASSWORD_ENTRY(w), TRUE);
        connect_entry(object, w);
        break;
    case KIND_TEXT_AREA: {
        w = gtk_scrolled_window_new();
        gtk_scrolled_window_set_policy(GTK_SCROLLED_WINDOW(w), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC);
        gtk_scrolled_window_set_has_frame(GTK_SCROLLED_WINDOW(w), TRUE);
        GtkWidget *view = gtk_text_view_new();
        gtk_text_view_set_wrap_mode(GTK_TEXT_VIEW(view), GTK_WRAP_WORD_CHAR);
        gtk_text_view_set_left_margin(GTK_TEXT_VIEW(view), 4);
        gtk_text_view_set_right_margin(GTK_TEXT_VIEW(view), 4);
        gtk_scrolled_window_set_child(GTK_SCROLLED_WINDOW(w), view);
        object->inner = view;
        g_signal_connect(gtk_text_view_get_buffer(GTK_TEXT_VIEW(view)), "changed", G_CALLBACK(buffer_changed), object);
        g_signal_connect(view, "preedit-changed", G_CALLBACK(preedit_changed), object);
        watch_focus(view, object);
        break;
    }
    case KIND_PROGRESS:
        w = gtk_progress_bar_new();
        gtk_widget_set_size_request(w, 96, -1);
        gtk_widget_set_valign(w, GTK_ALIGN_CENTER);
        break;
    case KIND_SPINNER:
        w = gtk_spinner_new();
        gtk_spinner_start(GTK_SPINNER(w));
        break;
    case KIND_DROPDOWN:
        w = gtk_drop_down_new(NULL, NULL);
        g_signal_connect(w, "notify::selected", G_CALLBACK(selected_changed), object);
        watch_focus(w, object);
        break;
    case KIND_RADIO_GROUP:
        w = gtk_box_new(GTK_ORIENTATION_VERTICAL, 2);
        object->inner = w;
        break;
    case KIND_STEPPER:
        w = gtk_spin_button_new_with_range(0, 100, 1);
        object->inner = w;
        g_signal_connect(w, "value-changed", G_CALLBACK(spin_changed), object);
        watch_focus(w, object);
        break;
    case KIND_LABEL:
        w = gtk_label_new("");
        gtk_label_set_xalign(GTK_LABEL(w), 0);
        break;
    case KIND_SCROLL_VIEW: {
        w = gtk_scrolled_window_new();
        object->document = gtk_fixed_new();
        gtk_scrolled_window_set_child(GTK_SCROLLED_WINDOW(w), object->document);
        g_signal_connect(gtk_scrolled_window_get_hadjustment(GTK_SCROLLED_WINDOW(w)), "value-changed", G_CALLBACK(scrolled_to), object);
        g_signal_connect(gtk_scrolled_window_get_vadjustment(GTK_SCROLLED_WINDOW(w)), "value-changed", G_CALLBACK(scrolled_to), object);
        break;
    }
    case KIND_MENU_ITEM: {
        object->action_name = g_strdup_printf("window%pitem%" PRIu64, (void *)s, element);
        object->action = g_simple_action_new(object->action_name, NULL);
        g_signal_connect(object->action, "activate", G_CALLBACK(menu_activated), object);
        g_action_map_add_action(G_ACTION_MAP(s->actions), G_ACTION(object->action));
        break;
    }
    case KIND_ALERT:
        object->buttons = g_ptr_array_new_with_free_func(g_free);
        object->cancel = g_cancellable_new();
        break;
    }
    if (w) {
        object->widget = w;
        g_object_ref_sink(w);
        g_object_set_data(G_OBJECT(w), "fabrum-object", object);
    }
    return object;
}

static void menu_remove_item(Object *object) {
    WindowState *s = object->owner;
    if (!object->menu) return;
    int n = g_menu_model_get_n_items(G_MENU_MODEL(object->menu));
    for (int i = 0; i < n; i++) {
        GVariant *action = g_menu_model_get_item_attribute_value(G_MENU_MODEL(object->menu), i, G_MENU_ATTRIBUTE_ACTION, G_VARIANT_TYPE_STRING);
        if (!action) continue;
        bool match = g_str_has_suffix(g_variant_get_string(action, NULL), object->action_name);
        g_variant_unref(action);
        if (match) {
            g_menu_remove(object->menu, i);
            break;
        }
    }
    // drop a menu fabrum made once it is empty
    if (g_menu_model_get_n_items(G_MENU_MODEL(object->menu)) == 0) {
        int bars = g_menu_model_get_n_items(G_MENU_MODEL(s->menubar));
        for (int i = 0; i < bars; i++) {
            GVariant *label = g_menu_model_get_item_attribute_value(G_MENU_MODEL(s->menubar), i, G_MENU_ATTRIBUTE_LABEL, G_VARIANT_TYPE_STRING);
            bool match = label && object->menu_title && strcmp(g_variant_get_string(label, NULL), object->menu_title) == 0;
            if (label) g_variant_unref(label);
            if (match) {
                g_menu_remove(s->menubar, i);
                break;
            }
        }
    }
    g_object_unref(object->menu);
    object->menu = NULL;
}

static void alert_dismiss(Object *object);

void fabrum_gtk_destroy(void *handle) {
    WindowState *s = object_of(handle)->owner;
    Object *object = object_of(handle);
    g_ptr_array_remove(s->all_objects, object);
    if (object->widget) {
        GtkWidget *parent = gtk_widget_get_parent(object->widget);
        if (parent && GTK_IS_FIXED(parent)) gtk_fixed_remove(GTK_FIXED(parent), object->widget);
        g_object_unref(object->widget);
    }
    if (object->action) {
        menu_remove_item(object);
        g_action_map_remove_action(G_ACTION_MAP(s->actions), object->action_name);
        g_object_unref(object->action);
    }
    if (object->alert) alert_dismiss(object);
    object->destroyed = true;
    if (object->cancel) g_object_unref(object->cancel);
    if (object->buttons) g_ptr_array_unref(object->buttons);
    g_free(object->action_name);
    g_free(object->menu_title);
    g_free(object->title);
    g_free(object->key);
    if (!object->pending) { fabrum_gtk_window_release(object->owner); g_free(object); }
}

static char *string_of(const char *bytes, size_t len) {
    return g_strndup(bytes, len);
}

void fabrum_gtk_set_title(void *handle, const char *bytes, size_t len) {
    Object *object = object_of(handle);
    char *title = string_of(bytes, len);
    switch (object->kind) {
    case KIND_BUTTON: gtk_button_set_label(GTK_BUTTON(object->widget), title); break;
    case KIND_CHECKBOX: gtk_check_button_set_label(GTK_CHECK_BUTTON(object->widget), title); break;
    case KIND_LABEL:
        gtk_label_set_text(GTK_LABEL(object->widget), title);
        limit_label_lines(object);
        break;
    case KIND_MENU_ITEM:
        g_free(object->title);
        object->title = g_strdup(title);
        break;
    case KIND_ALERT:
        g_free(object->title);
        object->title = g_strdup(title);
        break;
    }
    g_free(title);
}

void fabrum_gtk_set_message(void *handle, const char *bytes, size_t len) {
    Object *object = object_of(handle);
    g_free(object->key);
    object->key = string_of(bytes, len);
}

void fabrum_gtk_add_button(void *handle, const char *bytes, size_t len) {
    g_ptr_array_add(object_of(handle)->buttons, string_of(bytes, len));
}

static void alert_done(GObject *source, GAsyncResult *result, gpointer data) {
    WindowState *s = object_of(data)->owner;
    Object *object = data;
    GError *error = NULL;
    int index = gtk_alert_dialog_choose_finish(GTK_ALERT_DIALOG(source), result, &error);
    if (error) g_error_free(error);
    object->pending--;
    if (object->destroyed) { if (!object->pending) { fabrum_gtk_window_release(object->owner); g_free(object); } return; }
    if (!object->showing) return;
    object->showing = false;
    if (!error) report(s, object->id, EVENT_RESPONSE, index, NULL);
}

void fabrum_gtk_show_alert(void *handle) {
    WindowState *s = object_of(handle)->owner;
    Object *object = object_of(handle);
    if (object->showing) return;
    object->alert = gtk_alert_dialog_new("%s", object->title ? object->title : "");
    if (object->key) gtk_alert_dialog_set_detail(object->alert, object->key);
    const char **labels = g_new0(const char *, object->buttons->len + 1);
    for (guint i = 0; i < object->buttons->len; i++) labels[i] = g_ptr_array_index(object->buttons, i);
    gtk_alert_dialog_set_buttons(object->alert, labels);
    gtk_alert_dialog_set_default_button(object->alert, 0);
    g_free(labels);
    object->showing = true;
    object->pending++;
    gtk_alert_dialog_choose(object->alert, s->window, object->cancel, alert_done, object);
}

static void alert_dismiss(Object *object) {
    if (object->showing) {
        object->showing = false;
        g_cancellable_cancel(object->cancel);
    }
    if (object->alert) g_object_unref(object->alert);
    object->alert = NULL;
}

void fabrum_gtk_set_enabled(void *handle, bool enabled) {
    Object *object = object_of(handle);
    if (object->widget) gtk_widget_set_sensitive(object->widget, enabled);
    if (object->action) g_simple_action_set_enabled(object->action, enabled);
}

void fabrum_gtk_set_default(void *handle, bool is_default) {
    Object *object = object_of(handle);
    if (is_default) gtk_widget_add_css_class(object->widget, "suggested-action");
    else gtk_widget_remove_css_class(object->widget, "suggested-action");
}

void fabrum_gtk_set_placeholder(void *handle, const char *bytes, size_t len) {
    Object *object = object_of(handle);
    char *text = string_of(bytes, len);
    if (GTK_IS_ENTRY(object->widget)) gtk_entry_set_placeholder_text(GTK_ENTRY(object->widget), text);
    else if (GTK_IS_SEARCH_ENTRY(object->widget)) gtk_search_entry_set_placeholder_text(GTK_SEARCH_ENTRY(object->widget), text);
    g_free(text);
}

void fabrum_gtk_set_range(void *handle, double min, double max) {
    Object *object = object_of(handle);
    if (GTK_IS_SPIN_BUTTON(object->widget)) gtk_spin_button_set_range(GTK_SPIN_BUTTON(object->widget), min, max);
    else if (GTK_IS_RANGE(object->widget)) gtk_range_set_range(GTK_RANGE(object->widget), min, max);
}

void fabrum_gtk_set_increment(void *handle, double step) {
    gtk_spin_button_set_increments(GTK_SPIN_BUTTON(object_of(handle)->widget), step, step * 10);
}

void fabrum_gtk_set_bool(void *handle, bool on) {
    Object *object = object_of(handle);
    if (GTK_IS_SWITCH(object->widget)) {
        g_signal_handlers_block_by_func(object->widget, switched, object);
        gtk_switch_set_active(GTK_SWITCH(object->widget), on);
        g_signal_handlers_unblock_by_func(object->widget, switched, object);
    } else {
        g_signal_handlers_block_by_func(object->widget, toggled, object);
        gtk_check_button_set_active(GTK_CHECK_BUTTON(object->widget), on);
        g_signal_handlers_unblock_by_func(object->widget, toggled, object);
    }
}

void fabrum_gtk_set_number(void *handle, double value) {
    Object *object = object_of(handle);
    if (GTK_IS_SPIN_BUTTON(object->widget)) {
        g_signal_handlers_block_by_func(object->widget, spin_changed, object);
        gtk_spin_button_set_value(GTK_SPIN_BUTTON(object->widget), value);
        g_signal_handlers_unblock_by_func(object->widget, spin_changed, object);
    } else if (GTK_IS_RANGE(object->widget)) {
        g_signal_handlers_block_by_func(object->widget, value_changed, object);
        gtk_range_set_value(GTK_RANGE(object->widget), value);
        g_signal_handlers_unblock_by_func(object->widget, value_changed, object);
    }
}

// Writes a field's or area's text, with the caret at the end, without
// reporting it back.
void fabrum_gtk_set_text(void *handle, const char *bytes, size_t len) {
    Object *object = object_of(handle);
    char *text = string_of(bytes, len);
    if (object->kind == KIND_TEXT_AREA) {
        GtkTextBuffer *buffer = gtk_text_view_get_buffer(GTK_TEXT_VIEW(object->inner));
        g_signal_handlers_block_by_func(buffer, buffer_changed, object);
        gtk_text_buffer_set_text(buffer, text, -1);
        g_signal_handlers_unblock_by_func(buffer, buffer_changed, object);
        GtkTextIter end;
        gtk_text_buffer_get_end_iter(buffer, &end);
        gtk_text_buffer_place_cursor(buffer, &end);
    } else {
        g_signal_handlers_block_by_func(object->widget, entry_changed, object);
        gtk_editable_set_text(GTK_EDITABLE(object->widget), text);
        g_signal_handlers_unblock_by_func(object->widget, entry_changed, object);
        gtk_editable_set_position(GTK_EDITABLE(object->widget), -1);
    }
    g_free(text);
}

void fabrum_gtk_set_progress(void *handle, double value, bool indeterminate) {
    GtkProgressBar *bar = GTK_PROGRESS_BAR(object_of(handle)->widget);
    if (indeterminate) gtk_progress_bar_pulse(bar);
    else gtk_progress_bar_set_fraction(bar, value);
}

void fabrum_gtk_set_spinner_size(void *handle, bool small) {
    gtk_widget_set_size_request(object_of(handle)->widget, small ? 16 : 32, small ? 16 : 32);
}

void fabrum_gtk_set_items(void *handle, const char *const *titles, const size_t *lengths, size_t count) {
    Object *object = object_of(handle);
    if (object->kind == KIND_DROPDOWN) {
        GtkStringList *list = gtk_string_list_new(NULL);
        for (size_t i = 0; i < count; i++) {
            char *title = string_of(titles[i], lengths[i]);
            gtk_string_list_append(list, title);
            g_free(title);
        }
        g_signal_handlers_block_by_func(object->widget, selected_changed, object);
        gtk_drop_down_set_model(GTK_DROP_DOWN(object->widget), G_LIST_MODEL(list));
        g_signal_handlers_unblock_by_func(object->widget, selected_changed, object);
        g_object_unref(list);
    } else if (object->kind == KIND_RADIO_GROUP) {
        GtkWidget *child;
        while ((child = gtk_widget_get_first_child(object->inner))) gtk_box_remove(GTK_BOX(object->inner), child);
        GtkWidget *group = NULL;
        for (size_t i = 0; i < count; i++) {
            char *title = string_of(titles[i], lengths[i]);
            GtkWidget *button = gtk_check_button_new_with_label(title);
            g_free(title);
            if (group) gtk_check_button_set_group(GTK_CHECK_BUTTON(button), GTK_CHECK_BUTTON(group));
            else group = button;
            g_signal_connect(button, "toggled", G_CALLBACK(radio_toggled), object);
            watch_focus(button, object);
            gtk_box_append(GTK_BOX(object->inner), button);
        }
    }
}

void fabrum_gtk_set_selection(void *handle, long index) {
    Object *object = object_of(handle);
    if (object->kind == KIND_DROPDOWN) {
        g_signal_handlers_block_by_func(object->widget, selected_changed, object);
        gtk_drop_down_set_selected(GTK_DROP_DOWN(object->widget), index < 0 ? GTK_INVALID_LIST_POSITION : (guint)index);
        g_signal_handlers_unblock_by_func(object->widget, selected_changed, object);
    } else if (object->kind == KIND_RADIO_GROUP) {
        long i = 0;
        for (GtkWidget *child = gtk_widget_get_first_child(object->inner); child; child = gtk_widget_get_next_sibling(child), i++) {
            g_signal_handlers_block_by_func(child, radio_toggled, object);
            gtk_check_button_set_active(GTK_CHECK_BUTTON(child), i == index);
            g_signal_handlers_unblock_by_func(child, radio_toggled, object);
        }
    }
}

void fabrum_gtk_set_horizontal(void *handle, bool horizontal) {
    Object *object = object_of(handle);
    object->horizontal = horizontal;
    gtk_orientable_set_orientation(GTK_ORIENTABLE(object->inner), horizontal ? GTK_ORIENTATION_HORIZONTAL : GTK_ORIENTATION_VERTICAL);
    gtk_box_set_spacing(GTK_BOX(object->inner), horizontal ? 12 : 2);
}

void fabrum_gtk_set_label_style(void *handle, bool wrap, bool selectable, double font_size, bool secondary) {
    GtkLabel *label = GTK_LABEL(object_of(handle)->widget);
    gtk_label_set_wrap(label, wrap);
    gtk_label_set_wrap_mode(label, PANGO_WRAP_WORD_CHAR);
    gtk_label_set_ellipsize(label, PANGO_ELLIPSIZE_END);
    gtk_label_set_selectable(label, selectable);
    if (secondary) gtk_widget_add_css_class(GTK_WIDGET(label), "dim-label");
    else gtk_widget_remove_css_class(GTK_WIDGET(label), "dim-label");
    if (font_size > 0) {
        PangoAttrList *attrs = pango_attr_list_new();
        pango_attr_list_insert(attrs, pango_attr_size_new_absolute((int)(font_size * PANGO_SCALE)));
        gtk_label_set_attributes(label, attrs);
        pango_attr_list_unref(attrs);
    } else {
        gtk_label_set_attributes(label, NULL);
    }
    limit_label_lines(object_of(handle));
}

// Puts a menu item in the menu titled `menu` of the menu bar, making the
// menu if missing.
void fabrum_gtk_place_menu_item(void *handle, const char *bytes, size_t len) {
    WindowState *s = object_of(handle)->owner;
    Object *object = object_of(handle);
    char *title = string_of(bytes, len);
    if (object->menu && object->menu_title && strcmp(object->menu_title, title) == 0) {
        g_free(title);
        return;
    }
    menu_remove_item(object);
    GMenu *menu = NULL;
    int n = g_menu_model_get_n_items(G_MENU_MODEL(s->menubar));
    for (int i = 0; i < n && !menu; i++) {
        GVariant *label = g_menu_model_get_item_attribute_value(G_MENU_MODEL(s->menubar), i, G_MENU_ATTRIBUTE_LABEL, G_VARIANT_TYPE_STRING);
        if (label && strcmp(g_variant_get_string(label, NULL), title) == 0) {
            GMenuModel *sub = g_menu_model_get_item_link(G_MENU_MODEL(s->menubar), i, G_MENU_LINK_SUBMENU);
            if (sub) menu = G_MENU(sub);
        }
        if (label) g_variant_unref(label);
    }
    if (!menu) {
        menu = g_menu_new();
        g_menu_append_submenu(s->menubar, title, G_MENU_MODEL(menu));
    }
    char *detailed = g_strdup_printf("win.%s", object->action_name);
    g_menu_append(menu, object->title ? object->title : "", detailed);
    g_free(detailed);
    object->menu = menu;
    g_free(object->menu_title);
    object->menu_title = title;
}

void fabrum_gtk_set_key_equivalent(void *handle, const char *bytes, size_t len) {
    Object *object = object_of(handle);
    char *detailed = g_strdup_printf("win.%s", object->action_name);
    if (len > 0) {
        char *key = string_of(bytes, len);
        char *accel = g_strdup_printf("<Primary>%s", key);
        const char *accels[] = {accel, NULL};
        gtk_application_set_accels_for_action(application, detailed, accels);
        g_free(accel);
        g_free(key);
    } else {
        const char *none[] = {NULL};
        gtk_application_set_accels_for_action(application, detailed, none);
    }
    g_free(detailed);
}

// Frames: a widget's place in its parent fixed, and its size.
// GtkFixed gives a child at least the minimum height of its content, so a
// wrapping label in a frame shorter than its text would overflow the frame.
// A line limit makes its minimum height fit, and the ellipsis shows that
// text is cut. `fabrum_gtk_fitting_size` lifts the limit to measure.
static void limit_label_lines(Object *object) {
    GtkLabel *label = GTK_LABEL(object->widget);
    double height = object->frame_h;
    if (!gtk_label_get_wrap(label) || height <= 0) return;
    PangoLayout *layout = gtk_label_get_layout(label);
    PangoLayoutLine *line = pango_layout_get_line_readonly(layout, 0);
    if (!line) return;
    PangoRectangle logical;
    pango_layout_line_get_extents(line, NULL, &logical);
    double line_height = (double)logical.height / PANGO_SCALE;
    if (line_height < 1) return;
    int lines = (int)(height / line_height);
    gtk_label_set_lines(label, lines < 1 ? 1 : lines);
}

void fabrum_gtk_set_frame(void *handle, double x, double y, double w, double h) {
    Object *object = object_of(handle);
    GtkWidget *parent = gtk_widget_get_parent(object->widget);
    object->x = x;
    object->y = y;
    if (parent && GTK_IS_FIXED(parent)) gtk_fixed_move(GTK_FIXED(parent), object->widget, x, y);
    gtk_widget_set_size_request(object->widget, (int)w, (int)h);
    object->frame_h = h;
    if (object->kind == KIND_LABEL) limit_label_lines(object);
}

void fabrum_gtk_set_scroll_axes(void *handle, bool horizontal, bool vertical) {
    gtk_scrolled_window_set_policy(GTK_SCROLLED_WINDOW(object_of(handle)->widget), horizontal ? GTK_POLICY_AUTOMATIC : GTK_POLICY_NEVER, vertical ? GTK_POLICY_AUTOMATIC : GTK_POLICY_NEVER);
}

void fabrum_gtk_set_content_size(void *handle, double w, double h) {
    Object *object = object_of(handle);
    object->content_w = w;
    object->content_h = h;
    gtk_widget_set_size_request(object->document, (int)w, (int)h);
}

// The size a widget wants, under a width limit (0 for none): a wrapping
// label gives the height of its text wrapped to the limit.
void fabrum_gtk_fitting_size(void *handle, double max_width, double *w, double *h) {
    Object *object = object_of(handle);
    GtkWidget *widget = object->widget;
    if (!widget) {
        *w = 0;
        *h = 0;
        return;
    }
    int min_w, nat_w, min_h, nat_h;
    int lines = -1;
    if (object->kind == KIND_LABEL) {
        lines = gtk_label_get_lines(GTK_LABEL(widget));
        gtk_label_set_lines(GTK_LABEL(widget), -1);
    }
    gtk_widget_measure(widget, GTK_ORIENTATION_HORIZONTAL, -1, &min_w, &nat_w, NULL, NULL);
    int width = nat_w;
    if (object->kind == KIND_LABEL && max_width > 0 && width > max_width) width = (int)max_width;
    gtk_widget_measure(widget, GTK_ORIENTATION_VERTICAL, width, &min_h, &nat_h, NULL, NULL);
    // widgets that fill their width fit to none, as AppKit's do
    *w = (object->kind == KIND_PROGRESS || object->kind == KIND_SLIDER || object->kind == KIND_TEXT_FIELD || object->kind == KIND_TEXT_AREA || object->kind == KIND_SEARCH_FIELD || object->kind == KIND_SECURE_FIELD) ? 0 : width;
    *h = nat_h;
    if (object->kind == KIND_LABEL) gtk_label_set_lines(GTK_LABEL(widget), lines);
    if (object->kind == KIND_TEXT_AREA) *h = 3 * 20 + 8;
}

bool fabrum_gtk_is_composing(void *handle) {
    return object_of(handle)->composing;
}

static GtkWidget *focus_target(Object *object) {
    if (object->kind == KIND_RADIO_GROUP) {
        for (GtkWidget *child = gtk_widget_get_first_child(object->inner); child; child = gtk_widget_get_next_sibling(child)) {
            if (gtk_check_button_get_active(GTK_CHECK_BUTTON(child))) return child;
        }
        return gtk_widget_get_first_child(object->inner);
    }
    GtkWidget *target = object->inner ? object->inner : object->widget;
    // an entry or a spin button hands focus to the GtkText inside it, and is
    // not focusable itself, so Tab would skip it
    if (target && GTK_IS_EDITABLE(target)) {
        GtkWidget *delegate = GTK_WIDGET(gtk_editable_get_delegate(GTK_EDITABLE(target)));
        if (delegate) return delegate;
    }
    return target;
}

bool fabrum_gtk_can_focus(void *handle) {
    Object *object = object_of(handle);
    if (!object->widget || !gtk_widget_get_parent(object->widget)) return false;
    GtkWidget *target = focus_target(object);
    // GTK's Tab reaches every control, as macOS's full keyboard access does
    return target && gtk_widget_get_focusable(target) && gtk_widget_get_sensitive(target);
}

void fabrum_gtk_focus(WindowState *s, void *handle, int canvas) {
    if (!s->window) return;
    if (handle) {
        Object *object = object_of(handle);
        GtkWidget *target = focus_target(object);
        if (target) gtk_widget_grab_focus(target);
    } else if (canvas) {
        gtk_widget_grab_focus(canvas_at(s, 0));
    } else {
        gtk_window_set_focus(s->window, NULL);
    }
}

// Stacks the children of the host, or of a scrolled window's document:
// canvas layers and native widgets, bottom to top. Canvases in the host
// above its base take presses where they drew something.
void fabrum_gtk_arrange(WindowState *s, void *container, const fabrum_gtk_slot *slots, size_t count) {
    prepare(s);
    Object *holder = container ? object_of(container) : NULL;
    GtkWidget *fixed = holder ? holder->document : s->host_fixed;
    GtkWidget *previous = NULL;
    if (!holder) g_array_set_size(s->host_upper, 0);
    for (size_t i = 0; i < count; i++) {
        GtkWidget *child;
        if (slots[i].canvas >= 0) {
            unsigned layer = (unsigned)slots[i].canvas;
            child = canvas_at(s, layer);
            // the host's base canvas is the overlay's child, under the fixed
            if (!holder && layer == 0) continue;
            if (!holder) g_array_prepend_val(s->host_upper, layer);
            double w = holder ? holder->content_w : gtk_widget_get_width(s->overlay);
            double h = holder ? holder->content_h : gtk_widget_get_height(s->overlay);
            gtk_widget_set_size_request(child, (int)w, (int)h);
        } else {
            child = object_of(slots[i].widget)->widget;
        }
        GtkWidget *parent = gtk_widget_get_parent(child);
        if (parent != fixed) {
            if (parent && GTK_IS_FIXED(parent)) gtk_fixed_remove(GTK_FIXED(parent), child);
            Object *moved = slots[i].canvas >= 0 ? NULL : object_of(slots[i].widget);
            gtk_fixed_put(GTK_FIXED(fixed), child, moved ? moved->x : 0, moved ? moved->y : 0);
        }
        // in paint order: each after the one before
        if (previous ? gtk_widget_get_prev_sibling(child) != previous : gtk_widget_get_prev_sibling(child) != NULL) {
            gtk_widget_insert_after(child, fixed, previous);
        }
        previous = child;
    }
}

void fabrum_gtk_damage_layer(WindowState *s, unsigned layer) {
    if (layer < s->canvases->len) gtk_widget_queue_draw(g_ptr_array_index(s->canvases, layer));
}

static void rgba_of(const GdkRGBA *c, double out[4]) {
    out[0] = c->red;
    out[1] = c->green;
    out[2] = c->blue;
    out[3] = c->alpha;
}

static void named_color(GtkWidget *widget, const char *name, double fallback[4], double out[4]) {
    GdkRGBA c;
    G_GNUC_BEGIN_IGNORE_DEPRECATIONS
    if (widget && gtk_style_context_lookup_color(gtk_widget_get_style_context(widget), name, &c)) {
        rgba_of(&c, out);
        return;
    }
    G_GNUC_END_IGNORE_DEPRECATIONS
    memcpy(out, fallback, 4 * sizeof(double));
}

void fabrum_gtk_theme(WindowState *s, fabrum_gtk_theme_values *out) {
    prepare(s);
    GtkWidget *widget = s->window ? GTK_WIDGET(s->window) : s->host_fixed;
    GdkRGBA fg = {0, 0, 0, 1};
    if (s->window) gtk_widget_get_color(widget, &fg);
    rgba_of(&fg, out->text);
    double secondary[4] = {fg.red, fg.green, fg.blue, 0.55};
    memcpy(out->secondary_text, secondary, sizeof secondary);
    double accent_fallback[4] = {53 / 255.0, 132 / 255.0, 228 / 255.0, 1};
    double window_fallback[4] = {246 / 255.0, 245 / 255.0, 244 / 255.0, 1};
    double view_fallback[4] = {1, 1, 1, 1};
    double borders_fallback[4] = {0, 0, 0, 0.15};
    named_color(widget, "accent_bg_color", accent_fallback, out->accent);
    named_color(widget, "window_bg_color", window_fallback, out->window_background);
    if (s->options_copy.transparent) memset(out->window_background, 0, sizeof(out->window_background));
    named_color(widget, "view_bg_color", view_fallback, out->control_background);
    named_color(widget, "borders", borders_fallback, out->separator);
    memcpy(out->focus_ring, out->accent, sizeof out->focus_ring);
    out->focus_ring[3] = 0.5;
    // the toolkit's font size, in points at 96 dpi
    char *font_name = NULL;
    g_object_get(gtk_settings_get_default(), "gtk-font-name", &font_name, NULL);
    double points = 10;
    if (font_name) {
        PangoFontDescription *desc = pango_font_description_from_string(font_name);
        if (pango_font_description_get_size(desc) > 0) {
            points = (double)pango_font_description_get_size(desc) / PANGO_SCALE;
            if (!pango_font_description_get_size_is_absolute(desc)) points = points * 96 / 72;
        }
        pango_font_description_free(desc);
        g_free(font_name);
    }
    out->font_size = points;
    static double control_height = 0;
    if (control_height == 0) {
        GtkWidget *probe = gtk_button_new_with_label("M");
        g_object_ref_sink(probe);
        int min_h, nat_h;
        gtk_widget_measure(probe, GTK_ORIENTATION_VERTICAL, -1, &min_h, &nat_h, NULL, NULL);
        control_height = nat_h;
        g_object_unref(probe);
    }
    out->control_height = control_height;
    out->full_keyboard_access = 1;
    gboolean dark = FALSE;
    g_object_get(gtk_settings_get_default(), "gtk-application-prefer-dark-theme", &dark, NULL);
    out->dark = dark;
}

// The font family the toolkit uses, for the canvas's text.
size_t fabrum_gtk_font_family(char *out, size_t cap) {
    char *font_name = NULL;
    g_object_get(gtk_settings_get_default(), "gtk-font-name", &font_name, NULL);
    if (!font_name) return 0;
    PangoFontDescription *desc = pango_font_description_from_string(font_name);
    const char *family = pango_font_description_get_family(desc);
    size_t n = family ? strlen(family) : 0;
    if (n > cap) n = cap;
    if (n) memcpy(out, family, n);
    pango_font_description_free(desc);
    g_free(font_name);
    return n;
}

// Automation: what debug scripts do, in process.

// Draws the window's content into a PNG at `path`, at `scale` pixels per
// point, through the widget's paintable: native widgets included.
bool fabrum_gtk_snapshot(WindowState *s, const char *path, double scale) {
    if (!s->window || !s->overlay) return false;
    if (scale <= 0) scale = gtk_widget_get_scale_factor(s->overlay);
    int w = gtk_widget_get_width(s->overlay), h = gtk_widget_get_height(s->overlay);
    GdkPaintable *paintable = gtk_widget_paintable_new(s->overlay);
    GtkSnapshot *snapshot = gtk_snapshot_new();
    gdk_paintable_snapshot(paintable, snapshot, w, h);
    GskRenderNode *node = gtk_snapshot_free_to_node(snapshot);
    g_object_unref(paintable);
    if (!node) return false;
    cairo_surface_t *surface = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, (int)(w * scale), (int)(h * scale));
    cairo_t *cr = cairo_create(surface);
    cairo_scale(cr, scale, scale);
    gsk_render_node_draw(node, cr);
    cairo_destroy(cr);
    gsk_render_node_unref(node);
    bool ok = cairo_surface_write_to_png(surface, path) == CAIRO_STATUS_SUCCESS;
    cairo_surface_destroy(surface);
    return ok;
}

void fabrum_gtk_perform_click(void *handle) {
    Object *object = object_of(handle);
    switch (object->kind) {
    case KIND_BUTTON: gtk_widget_activate(object->widget); break;
    case KIND_CHECKBOX: gtk_check_button_set_active(GTK_CHECK_BUTTON(object->widget), !gtk_check_button_get_active(GTK_CHECK_BUTTON(object->widget))); break;
    case KIND_SWITCH: gtk_switch_set_active(GTK_SWITCH(object->widget), !gtk_switch_get_active(GTK_SWITCH(object->widget))); break;
    case KIND_MENU_ITEM: g_action_activate(G_ACTION(object->action), NULL); break;
    }
}

// Types `text` into a field or area at its caret, as the keyboard's text
// input does, reporting the change.
void fabrum_gtk_type(void *handle, const char *bytes, size_t len) {
    WindowState *s = object_of(handle)->owner;
    Object *object = object_of(handle);
    fabrum_gtk_focus(s, handle, 0);
    if (object->kind == KIND_TEXT_AREA) {
        gtk_text_buffer_insert_at_cursor(gtk_text_view_get_buffer(GTK_TEXT_VIEW(object->inner)), bytes, (int)len);
    } else {
        int position = gtk_editable_get_position(GTK_EDITABLE(object->widget));
        gtk_editable_insert_text(GTK_EDITABLE(object->widget), bytes, (int)len, &position);
        gtk_editable_set_position(GTK_EDITABLE(object->widget), position);
    }
}

size_t fabrum_gtk_text(void *handle, char *out, size_t cap) {
    Object *object = object_of(handle);
    char *text;
    if (object->kind == KIND_TEXT_AREA) {
        GtkTextBuffer *buffer = gtk_text_view_get_buffer(GTK_TEXT_VIEW(object->inner));
        GtkTextIter start, end;
        gtk_text_buffer_get_bounds(buffer, &start, &end);
        text = gtk_text_buffer_get_text(buffer, &start, &end, FALSE);
    } else {
        text = g_strdup(gtk_editable_get_text(GTK_EDITABLE(object->widget)));
    }
    size_t n = strlen(text);
    if (n > cap) n = cap;
    memcpy(out, text, n);
    g_free(text);
    return n;
}

void fabrum_gtk_newline(void *handle) {
    WindowState *s = object_of(handle)->owner;
    Object *object = object_of(handle);
    if (object->kind == KIND_TEXT_AREA) gtk_text_buffer_insert_at_cursor(gtk_text_view_get_buffer(GTK_TEXT_VIEW(object->inner)), "\n", 1);
    else if (GTK_IS_ENTRY(object->widget) || GTK_IS_SEARCH_ENTRY(object->widget)) report(s, object->id, EVENT_SUBMIT, 0, NULL);
}

void fabrum_gtk_slide(void *handle, double value) {
    gtk_range_set_value(GTK_RANGE(object_of(handle)->widget), value);
}

void fabrum_gtk_select(void *handle, long index) {
    Object *object = object_of(handle);
    if (object->kind == KIND_DROPDOWN) gtk_drop_down_set_selected(GTK_DROP_DOWN(object->widget), (guint)index);
    else if (object->kind == KIND_RADIO_GROUP) {
        long i = 0;
        for (GtkWidget *child = gtk_widget_get_first_child(object->inner); child; child = gtk_widget_get_next_sibling(child), i++) {
            if (i == index) gtk_check_button_set_active(GTK_CHECK_BUTTON(child), TRUE);
        }
    }
}

void fabrum_gtk_step(void *handle, long steps) {
    GtkSpinButton *spin = GTK_SPIN_BUTTON(object_of(handle)->widget);
    double step, page;
    gtk_spin_button_get_increments(spin, &step, &page);
    gtk_spin_button_set_value(spin, gtk_spin_button_get_value(spin) + steps * step);
}

void fabrum_gtk_scroll_to(void *handle, double x, double y) {
    GtkScrolledWindow *sw = GTK_SCROLLED_WINDOW(object_of(handle)->widget);
    gtk_adjustment_set_value(gtk_scrolled_window_get_hadjustment(sw), x);
    gtk_adjustment_set_value(gtk_scrolled_window_get_vadjustment(sw), y);
}

void fabrum_gtk_tab(WindowState *s, int forward) {
    s->host.tab(s->host.ctx, forward);
}

// Answers the alert being shown (a declared one, or a confirm) with the
// button at `index`: the dialog is cancelled, and the answer reported as
// the button would have.
void fabrum_gtk_answer_alert(WindowState *s, int index) {
    if (s->pending_confirm) {
        PendingChoice *pending = s->pending_confirm;
        s->pending_confirm = NULL;
        pending->answered = true;
        pending->done(pending->ctx, index);
        g_cancellable_cancel(pending->cancel);
        return;
    }
    // a declared alert: the one showing
    if (!s->all_objects) return;
    for (guint i = 0; i < s->all_objects->len; i++) {
        Object *object = g_ptr_array_index(s->all_objects, i);
        if (object->kind == KIND_ALERT && object->showing) {
            object->showing = false;
            g_cancellable_cancel(object->cancel);
            report(s, object->id, EVENT_RESPONSE, index, NULL);
            return;
        }
    }
}

bool fabrum_gtk_answer_popup(WindowState *s, long id) {
    Popup *p = s->popup;
    if (!p) return false;
    popup_answer(p, id);
    gtk_popover_popdown(GTK_POPOVER(p->popover));
    return true;
}

bool fabrum_gtk_answer_open_panel(WindowState *s, const char *path) {
    PendingFile *pending = s->pending_file;
    if (!pending) return false;
    s->pending_file = NULL;
    pending->answered = true;
    pending->done(pending->ctx, path, path ? strlen(path) : 0);
    g_cancellable_cancel(pending->cancel);
    return true;
}

bool fabrum_gtk_choose_menu(WindowState *s, const char *menu, const char *title) {
    if (!s->all_objects) return false;
    for (guint i = 0; i < s->all_objects->len; i++) {
        Object *object = g_ptr_array_index(s->all_objects, i);
        if (object->kind == KIND_MENU_ITEM && object->menu_title && object->title && strcmp(object->menu_title, menu) == 0 && strcmp(object->title, title) == 0) {
            g_action_activate(G_ACTION(object->action), NULL);
            return true;
        }
    }
    return false;
}

void fabrum_gtk_resize(WindowState *s, double width, double height) {
    gtk_window_set_default_size(s->window, (int)width, (int)height);
}

// Where a native widget is, in points from the top left of the window's
// content, and the width its label text wants: out is x, y, width,
// height, scale factor, and (for a label) 1 if its text is cut short with
// an ellipsis, else 0.
bool fabrum_gtk_widget_info(void *handle, double out[6]) {
    Object *object = object_of(handle);
    if (!object->widget || !object->owner->overlay) return false;
    graphene_rect_t bounds;
    if (!gtk_widget_compute_bounds(object->widget, object->owner->overlay, &bounds)) return false;
    out[0] = bounds.origin.x;
    out[1] = bounds.origin.y;
    out[2] = bounds.size.width;
    out[3] = bounds.size.height;
    out[4] = gtk_widget_get_scale_factor(object->widget);
    out[5] = object->kind == KIND_LABEL && pango_layout_is_ellipsized(gtk_label_get_layout(GTK_LABEL(object->widget))) ? 1 : 0;
    return true;
}

// The font Pango resolves for a native widget's text, as a description
// string such as "Cantarell 11", and its pixel size.
size_t fabrum_gtk_widget_font(void *handle, char *out, size_t cap) {
    Object *object = object_of(handle);
    GtkWidget *widget = object->inner ? object->inner : object->widget;
    if (!widget || !cap) return 0;
    if (GTK_IS_BUTTON(widget) && gtk_button_get_child(GTK_BUTTON(widget))) widget = gtk_button_get_child(GTK_BUTTON(widget));
    PangoFontDescription *desc = pango_font_description_copy(pango_context_get_font_description(gtk_widget_get_pango_context(widget)));
    char *text = pango_font_description_to_string(desc);
    size_t n = strlen(text);
    if (n > cap) n = cap;
    memcpy(out, text, n);
    g_free(text);
    pango_font_description_free(desc);
    return n;
}

// Where the content is in the window, in points: out is x, y, width,
// height, the scale factor, and the device scale of the last canvas drawn,
// the number of canvas draws and their total time in microseconds.
bool fabrum_gtk_content_info(WindowState *s, double out[8]) {
    if (!s->window || !s->overlay) return false;
    graphene_rect_t bounds;
    if (!gtk_widget_compute_bounds(s->overlay, GTK_WIDGET(s->window), &bounds)) return false;
    out[0] = bounds.origin.x;
    out[1] = bounds.origin.y;
    out[2] = bounds.size.width;
    out[3] = bounds.size.height;
    out[4] = gtk_widget_get_scale_factor(s->overlay);
    out[5] = s->draw_scale;
    out[6] = (double)s->draw_count;
    out[7] = (double)s->draw_microseconds;
    return true;
}

size_t fabrum_gtk_describe_focus(WindowState *s, char *out, size_t cap) {
    GtkWidget *focus = s->window ? gtk_window_get_focus(s->window) : NULL;
    char *text;
    if (focus && layer_of(focus) >= 0) text = g_strdup("canvas");
    else if (focus && object_of_widget(focus)) text = g_strdup_printf("%s %" PRIx64, G_OBJECT_TYPE_NAME(object_of_widget(focus)->widget), object_of_widget(focus)->id);
    else text = g_strdup(focus ? G_OBJECT_TYPE_NAME(focus) : "nothing");
    size_t n = strlen(text);
    if (n > cap) n = cap;
    memcpy(out, text, n);
    g_free(text);
    return n;
}

size_t fabrum_gtk_describe_hit(WindowState *s, double x, double y, char *out, size_t cap) {
    double lx, ly;
    GtkWidget *canvas = s->overlay ? canvas_under(s, x, y, &lx, &ly) : NULL;
    char *text;
    if (canvas) text = g_strdup_printf("canvas layer %d", layer_of(canvas));
    else {
        GtkWidget *picked = s->overlay ? gtk_widget_pick(s->overlay, x, y, GTK_PICK_DEFAULT) : NULL;
        Object *object = picked ? object_of_widget(picked) : NULL;
        text = object ? g_strdup_printf("%s %" PRIx64, G_OBJECT_TYPE_NAME(object->widget), object->id) : g_strdup(picked ? G_OBJECT_TYPE_NAME(picked) : "nothing");
    }
    size_t n = strlen(text);
    if (n > cap) n = cap;
    memcpy(out, text, n);
    g_free(text);
    return n;
}

