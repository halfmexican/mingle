/* window.vala
 *
 * Copyright 2023-2025 José Hunter
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <http://www.gnu.org/licenses/>.
 *
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

namespace Mingle {
    [GtkTemplate (ui = "/io/github/halfmexican/Mingle/gtk/window.ui")]
    public class Window : Adw.ApplicationWindow {
        // UI
        [GtkChild] private unowned Gtk.Stack window_stack;
        [GtkChild] private unowned Gtk.FlowBox left_emojis_flow_box;
        [GtkChild] private unowned Gtk.FlowBox right_emojis_flow_box;
        [GtkChild] private unowned Gtk.FlowBox combined_emojis_flow_box;
        [GtkChild] private unowned Gtk.ScrolledWindow combined_scrolled_window;
        [GtkChild] private unowned Gtk.ScrolledWindow left_scrolled_window;
        [GtkChild] private unowned Gtk.ScrolledWindow right_scrolled_window;
        [GtkChild] private unowned Adw.ToastOverlay toast_overlay;
        [GtkChild] private unowned Gtk.PopoverMenu popover_menu;
        [GtkChild] private unowned Adw.ToolbarView toolbar_view;
        [GtkChild] private unowned Gtk.Button randomize_button;
        [GtkChild] private unowned Gtk.ToggleButton search_button;
        [GtkChild] private unowned Adw.Breakpoint breakpoint;
        [GtkChild] private unowned Adw.Breakpoint search_breakpoint;
        [GtkChild] private unowned Gtk.Box content_box;
        [GtkChild] private unowned Gtk.SearchBar search_bar;
        [GtkChild] private unowned Gtk.SearchEntry search_entry;
        [GtkChild] private unowned Gtk.SearchBar left_search_bar;
        [GtkChild] private unowned Gtk.SearchEntry left_search_entry;
        [GtkChild] private unowned Gtk.SearchBar right_search_bar;
        [GtkChild] private unowned Gtk.SearchEntry right_search_entry;
        private GLib.Binding? scroll_binding;

        // Class variables
        private GLib.Settings settings = new GLib.Settings ("io.github.halfmexican.Mingle");
        private Mingle.StyleSwitcher style_switcher = new Mingle.StyleSwitcher ();
        private EmojiDataManager emoji_manager;
        private EmojiLabel left_emoji;
        private EmojiLabel right_emoji;

        // Codepoints
        private string prev_left_emoji;
        private string prev_right_emoji;

        // First pick owns the center list; later picks prepend pairs
        private string? world_codepoint;
        private bool world_from_left;

        // Transitions used for loading combined emojis
        private enum Transition {
            NONE,
            CROSSFADE,
            SLIDE,
            SWING,
            SWING_UP,
        }
        private Transition revealer_transition;

        // Lazy loading
        private const int BATCH_SIZE = 20;
        private uint batch_offset = 0;
        private bool breakpoint_applied;
        private bool search_collapsed;
        private bool updating_search_mode;
        public bool is_loading { get; private set; default = false; }

        // Constructor
        public Window (Mingle.Application app) {
            // Init
            GLib.Object (application : app); // base constructor
            popover_menu.add_child (style_switcher, "style-switcher"); // Add style switcher to popover menu
            setup_breakpoints ();
            update_transition_type ();
            bind_scroll_adjustments ();

            // Signals
            this.settings.changed.connect (handle_pref_change);
            this.bind_property ("is-loading", left_emojis_flow_box, "sensitive", BindingFlags.INVERT_BOOLEAN);
            combined_scrolled_window.edge_overshot.connect (on_edge_overshot); // Handles loading more emojis on scroll
            right_scrolled_window.window_placement = TOP_RIGHT;
                        left_emojis_flow_box.set_filter_func (filter_left_emojis);
            right_emojis_flow_box.set_filter_func (filter_right_emojis);
            left_search_entry.search_changed.connect (() => {
                left_emojis_flow_box.invalidate_filter ();
            });
            right_search_entry.search_changed.connect (() => {
                right_emojis_flow_box.invalidate_filter ();
            });
            search_entry.search_changed.connect (() => {
                left_emojis_flow_box.invalidate_filter ();
                right_emojis_flow_box.invalidate_filter ();
            });

            search_bar.notify["search-mode-enabled"].connect (() => {
                on_search_mode_changed (search_bar.search_mode_enabled);
            });
            left_search_bar.notify["search-mode-enabled"].connect (() => {
                on_search_mode_changed (left_search_bar.search_mode_enabled);
            });
            right_search_bar.notify["search-mode-enabled"].connect (() => {
                on_search_mode_changed (right_search_bar.search_mode_enabled);
            });

            // Keys go to whichever bar is visible
            left_search_bar.set_key_capture_widget (content_box);

            // Start thread to setup Emoji Manager once the window has been displayed
            this.show.connect (() => {
                start_setup_thread ();
            });
        }

        private async void setup_emoji_manager () {
            emoji_manager = yield new EmojiDataManager ();
            setup_emoji_flow_boxes ();
            apply_toolbar_view_style ();
        }

        private void start_setup_thread () {
            if (!Thread.supported ()) {
                warning ("Threads are not supported!\n");
                setup_emoji_manager.begin();
                return;
            }
            try {
                message ("Starting setup_emoji_manager thread\n");
                    new Thread<void>.try ("setup_emoji_manager_thread", () => {
                    setup_emoji_manager.begin ();
                    Idle.add (() => {
                        window_stack.set_visible_child (toast_overlay); // Switch to ToolbarView (Which is wrapped by toast overlay)
                        return false; // Remove the idle source
                    });
                });
            } catch (Error e) {
                error ("Error: %s\n", e.message);
            }

        }

        private void bind_scroll_adjustments () {
            unbind_scroll_adjustments ();
            Gtk.Adjustment left_adjustment = left_scrolled_window.get_vadjustment ();
            Gtk.Adjustment right_adjustment = right_scrolled_window.get_vadjustment ();
            scroll_binding = left_adjustment.bind_property (
                                                            "value",
                                                            right_adjustment,
                                                            "value",
                                                            BindingFlags.BIDIRECTIONAL | BindingFlags.SYNC_CREATE
            );
        }

        private void unbind_scroll_adjustments () {
            if (scroll_binding != null) {
                scroll_binding.unbind ();
                scroll_binding = null;
            }
        }

        private void handle_pref_change (string key) {
            switch (key) {
            case "headerbar-style":
                apply_toolbar_view_style ();
                break;
            case "transition-type":
                update_transition_type ();
                break;
            }
        }

        private bool filter_left_emojis (Gtk.FlowBoxChild child) {
            string search_text = search_collapsed ? search_entry.text : left_search_entry.text;
            return emoji_matches_search (child, search_text);
        }

        private bool filter_right_emojis (Gtk.FlowBoxChild child) {
            string search_text = search_collapsed ? search_entry.text : right_search_entry.text;
            return emoji_matches_search (child, search_text);
        }

        private bool emoji_matches_search (Gtk.FlowBoxChild child, string search_text) {
            Mingle.EmojiLabel emoji_label = (Mingle.EmojiLabel) child.get_child ();
            string up_search_text = search_text.up ();
            foreach (string keyword in emoji_label.keywords) {
                if (keyword.up ().contains (up_search_text)) {
                    return true;
                }
            }
            return false;
        }

        private void setup_emoji_flow_boxes () {
            left_emojis_flow_box.child_activated.connect ((item) => {
                handle_left_emoji_activation ((Mingle.EmojiLabel) item.child);
            });
            right_emojis_flow_box.child_activated.connect ((item) => {
                handle_right_emoji_activation ((Mingle.EmojiLabel) item.child);
            });
            emoji_manager.add_emojis_to_flowbox (left_emojis_flow_box);
            emoji_manager.add_emojis_to_flowbox (right_emojis_flow_box);
        }

        private void setup_breakpoints () {
            // Updates `breakpoint_applied` and our transition type
            breakpoint.apply.connect (() => {
                this.breakpoint_applied = true;
                update_transition_type ();
            });
            breakpoint.unapply.connect (() => {
                this.breakpoint_applied = false;
                update_transition_type ();
            });

            // Collapse the two per-side search bars into a single shared bar
            search_breakpoint.apply.connect (() => {
                this.search_collapsed = true;
                search_entry.text = left_search_entry.text;
                search_bar.set_key_capture_widget (content_box);
                left_search_bar.set_key_capture_widget (null);
                left_emojis_flow_box.invalidate_filter ();
                right_emojis_flow_box.invalidate_filter ();
            });
            search_breakpoint.unapply.connect (() => {
                this.search_collapsed = false;
                left_search_entry.text = search_entry.text;
                right_search_entry.text = search_entry.text;
                left_search_bar.set_key_capture_widget (content_box);
                search_bar.set_key_capture_widget (null);
                left_emojis_flow_box.invalidate_filter ();
                right_emojis_flow_box.invalidate_filter ();
            });
        }

        private void handle_left_emoji_activation (Mingle.EmojiLabel emoji_label, bool force_world = false) {
            left_emoji = emoji_label;
            string curr_left_emoji = left_emoji.codepoint;
            message (@"←Left Unicode: $curr_left_emoji, Emoji: $left_emoji");

            // Check for first-launch to determine if we show a little tip
            if (settings.get_boolean ("first-launch")) {
                create_and_show_toast ("Scroll down to load more emojis", 5);
                settings.set_boolean ("first-launch", false);
            }

            bool changed = curr_left_emoji != prev_left_emoji;
            if (changed) {
                prev_left_emoji = curr_left_emoji;
            }

            if (force_world || world_codepoint == null) {
                start_world (left_emoji, true);
                if (right_emoji != null) {
                    prepend_combined_emoji.begin (curr_left_emoji, right_emoji.codepoint, create_combined_emoji_revealer_transition (true));
                }
            } else if (changed && right_emoji != null) {
                // Pairing already underway: stack the pair on top
                prepend_combined_emoji.begin (curr_left_emoji, right_emoji.codepoint, create_combined_emoji_revealer_transition (true));
            }
            update_grid_sensitivities ();
            update_window_title ();
        }

        private void start_world (Mingle.EmojiLabel anchor_label, bool from_left) {
            if (is_loading) {
                // Don't clear mid-wave; retry once it lands
                Idle.add (() => {
                    start_world (anchor_label, from_left);
                    return false;
                });
                return;
            }

            combined_emojis_flow_box.remove_all ();
            batch_offset = 0;
            emoji_manager.clear_added_combinations ();
            world_codepoint = anchor_label.codepoint;
            world_from_left = from_left;
            populate_center_flow_box_lazy.begin ();
        }

        private void handle_right_emoji_activation (Mingle.EmojiLabel emoji_label) {
            right_emoji = emoji_label;
            string curr_right_emoji = right_emoji.codepoint;

            message (@"→Right Unicode: $curr_right_emoji, Emoji: $right_emoji");
            bool changed = curr_right_emoji != prev_right_emoji;
            if (changed) {
                prev_right_emoji = curr_right_emoji; // Update the last right emoji code
            }

            if (world_codepoint == null) {
                start_world (right_emoji, false);
            } else if (changed && left_emoji != null) {
                prepend_combined_emoji.begin (left_emoji.codepoint, curr_right_emoji, create_combined_emoji_revealer_transition (false));
            }
            update_grid_sensitivities ();
            update_window_title ();
        }

        private async void prepend_combined_emoji (string left_emoji_code, string right_emoji_code, Gtk.RevealerTransitionType transition) {
            string combination_key = left_emoji_code + right_emoji_code;

            bool load_success;
            EmojiCombination? new_emoji_combination = emoji_manager.get_combination (left_emoji_code, right_emoji_code);
            if (new_emoji_combination != null) {
                Mingle.CombinedEmoji combined_emoji = yield new Mingle.CombinedEmoji (new_emoji_combination, transition, out load_success);
                if (load_success) {
                    combined_emojis_flow_box.prepend (combined_emoji);
                    combined_emoji.reveal ();
                    combined_emoji.copied.connect (() => {
                        create_and_show_toast ("Image copied to clipboard", 2);
                    });
                    emoji_manager.add_combination (combination_key);
                } else {
                    warning ("Invalid Combination\n %s", new_emoji_combination.gstatic_url);
                    combined_emoji.destroy ();
                }
            } else {
                warning ("No valid URL for the combined emoji.\n");
            }
        }

        public async void populate_center_flow_box_lazy () {
            if (is_loading) {
                warning ("Already loading, aborting new call\n");
                return; // Early return if already loading
            }
            if (world_codepoint == null) {
                return;
            }

            string anchor_code = world_codepoint;
            bool anchor_from_left = world_from_left;

            is_loading = true;

            // Clear the flowbox if we're loading from the beginning
            if (batch_offset == 0) {
                combined_emojis_flow_box.remove_all ();
            }

            // Fetch a batch of combinations lazily
            Gee.List<Json.Object> batch = emoji_manager.lazy_load_combination_batch (anchor_code, batch_offset, BATCH_SIZE);

            if (batch.size <= 0) {
                message ("No more combinations to load\n");
                create_and_show_toast ("No more combinations", 4);
                is_loading = false; // Reset the loading state
                return;
            } else if (batch_offset > 0) {
                create_and_show_toast ("Loading More Combinations…", 2);
            }

            // Load images concurrently, reveal the whole batch as one wave
            BatchWave wave = new BatchWave ();
            wave.pending = batch.size;
            wave.slots = new Mingle.CombinedEmoji?[batch.size];
            wave.keys = new string[batch.size];
            Gtk.RevealerTransitionType transition = create_combined_emoji_revealer_transition (anchor_from_left);
            for (uint i = 0; i < batch.size; i++) {
                Json.Object combination_object = batch.get ((int) i);
                string other_code = combination_object.get_string_member ("rightEmojiCodepoint");
                if (other_code == anchor_code) {
                    other_code = combination_object.get_string_member ("leftEmojiCodepoint");
                }
                wave.keys[(int) i] = anchor_code + "_" + other_code;
                load_wave_item.begin (wave, (int) i, anchor_code, other_code, transition);
            }
        }

        private async void load_wave_item (BatchWave wave, int index, string anchor_code, string other_code, Gtk.RevealerTransitionType transition) {
            EmojiCombination? combination = emoji_manager.get_combination (anchor_code, other_code);
            if (combination != null) {
                bool load_success;
                Mingle.CombinedEmoji combined_emoji = yield new Mingle.CombinedEmoji (combination, transition, out load_success);
                wave.slots[index] = load_success ? combined_emoji : null;
                if (!load_success) {
                    warning ("Invalid Combination\n %s", combination.gstatic_url);
                }
            } else {
                warning ("No valid URL for the combined emoji.\n");
                wave.slots[index] = null;
            }

            wave.pending--;
            if (wave.pending == 0) {
                Idle.add (() => {
                    for (int i = 0; i < wave.slots.length; i++) {
                        if (wave.slots[i] == null) {
                            continue;
                        }
                        wave.slots[i].copied.connect (() => {
                            create_and_show_toast ("Image copied to clipboard", 2);
                        });
                        combined_emojis_flow_box.append (wave.slots[i]);
                        wave.slots[i].reveal ();
                        emoji_manager.add_combination (wave.keys[i]);
                    }
                    batch_offset += BATCH_SIZE;
                    is_loading = false;
                    return false;
                });
            }
        }

        [GtkCallback]
        public void select_random () {
            // Called when user clicks the "🎲" button
            // selects and activates a random emoji in the left flow box
            uint flowbox_length = emoji_manager.get_supported_emojis_length ();
            uint random_index = GLib.Random.int_range (0, (int32) flowbox_length);

            var child = left_emojis_flow_box.get_child_at_index ((int) random_index);
            left_emojis_flow_box.select_child (child);
            handle_left_emoji_activation ((Mingle.EmojiLabel) child.get_child (), true);
        }

        [GtkCallback]
        private void toggle_search () {
            // Check the state of the search button and update the search mode
            set_search_mode (search_button.active);
        }

        private void on_search_mode_changed (bool enabled) {
            // Search mode applies to all bars at once
            set_search_mode (enabled);
        }

        private void set_search_mode (bool enabled) {
            // Re-entrancy guard: setting these fires our own signals
            if (updating_search_mode) {
                return;
            }
            updating_search_mode = true;
            search_bar.search_mode_enabled = enabled;
            left_search_bar.search_mode_enabled = enabled;
            right_search_bar.search_mode_enabled = enabled;
            search_button.active = enabled;
            if (enabled) {
                unbind_scroll_adjustments ();
            } else {
                bind_scroll_adjustments ();
            }
            updating_search_mode = false;
        }

        private void create_and_show_toast (string message, int duration) {
            var toast = new Adw.Toast (message) {
                timeout = duration
            };
            toast_overlay.add_toast (toast);
        }

        // Combined Emoji Loading Transitions
        private void update_transition_type () {
            if (!breakpoint_applied) {
                this.revealer_transition = get_transition_type ();
            } else {
                if (get_transition_type () == Transition.NONE) {
                    this.revealer_transition = Transition.NONE;
                } else if (get_transition_type () == Transition.CROSSFADE) {
                    this.revealer_transition = Transition.CROSSFADE;
                } else {
                    this.revealer_transition = Transition.SWING_UP;
                }
            }
        }

        private Transition get_transition_type () {
            uint transition = settings.get_int ("transition-type");
            switch (transition) {
            case 0 : return Transition.NONE;
            case 1 : return Transition.CROSSFADE;
            case 2: return Transition.SLIDE;
            case 3: return Transition.SWING;
            default: return Transition.NONE;
            }
        }

        private Gtk.RevealerTransitionType create_combined_emoji_revealer_transition (bool direction) {
            // Returns a RevealerTranstionType based on user settings
            // 0 is left, 1 is right
            switch (this.revealer_transition) {
            case Transition.NONE:
                return Gtk.RevealerTransitionType.NONE;
            case Transition.CROSSFADE:
                return Gtk.RevealerTransitionType.CROSSFADE;
            case Transition.SLIDE:
                if (direction)
                    return Gtk.RevealerTransitionType.SLIDE_RIGHT;
                return Gtk.RevealerTransitionType.SLIDE_LEFT;
            case Transition.SWING:
                if (direction)
                    return Gtk.RevealerTransitionType.SWING_RIGHT;
                return Gtk.RevealerTransitionType.SWING_LEFT;
            case Transition.SWING_UP:
                return Gtk.RevealerTransitionType.SWING_UP;
            default:
                return Gtk.RevealerTransitionType.CROSSFADE;
            }
        }

        // Dim children that can't combine with the anchor
        private void update_grid_sensitivities () {
            update_side_sensitivity (right_emojis_flow_box, left_emoji);
            // Left grid only dims while right anchors it
            update_side_sensitivity (left_emojis_flow_box, left_emoji != null ? null : right_emoji);
        }

        private void update_side_sensitivity (Gtk.FlowBox flowbox, EmojiLabel? anchor) {
            int index = 0;
            Gtk.FlowBoxChild? child = flowbox.get_child_at_index (index);

            while (child != null) {
                bool combination_exists = anchor != null && anchor.combinations.has_key (((Mingle.EmojiLabel) child.get_child ()).codepoint);
                if (anchor == null || combination_exists) {
                    child.set_sensitive (true);
                    child.remove_css_class ("invalid");
                } else {
                    child.set_sensitive (false);
                    child.add_css_class ("invalid");
                }
                index++;
                child = flowbox.get_child_at_index (index);
            }
        }

      private void update_window_title () {
            string ? left = left_emoji?.to_string () ?? "?";
            string ? right = right_emoji?.to_string () ?? "?";
            this.set_title (@"Mingle: $left + $right");
        }

        // Toolbar Style
        private void apply_toolbar_view_style () {
            var style = get_toolbar_view_style ();
            toolbar_view.set_top_bar_style (style);
            randomize_button.visible = true;
            search_button.visible = true;
        }

        private Adw.ToolbarStyle get_toolbar_view_style () {
            uint style = settings.get_int ("headerbar-style");
            switch (style) {
            case 0:
                return Adw.ToolbarStyle.FLAT;
            case 1:
                return Adw.ToolbarStyle.RAISED;
            case 2:
                return Adw.ToolbarStyle.RAISED_BORDER;
            default:
                return Adw.ToolbarStyle.RAISED;
            }
        }

        private void on_edge_overshot (Gtk.PositionType pos_type) {
            // Loads more emojis when we scroll
            if (pos_type != BOTTOM) {
                return; // We are only interested in the bottom edge
            }

            if (!is_loading) {
                // Load the next batch of combined emojis
                populate_center_flow_box_lazy.begin ();
            }
        }
    }

    // In-flight batch while images load
    private class BatchWave {
        public int pending;
        public Mingle.CombinedEmoji?[] slots;
        public string[] keys;
    }
}
