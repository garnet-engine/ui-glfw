require "garnet-ui/gamepad"
require "glfw"

module Garnet::UI
  # Bridges GLFW's queued callbacks to the application-owned router.
  #
  # This adapter owns the window's input callbacks. Rather than installing
  # your own `on_key` (which would replace the UI's), pass *devices*: keys
  # the UI does not claim, and their releases, are forwarded to that
  # `Input::Devices` as neutral keys, and focus changes follow. Gameplay then
  # reads `Input::Devices` or the `Input::Plugin` actions. Apps built with
  # `Garnet::App::Desktop` and the UI plugin need neither and should not use
  # this class.
  #
  # The adapter keeps `Router#modifiers` in step with the modifiers GLFW
  # reports, so UI events carry them. A focused `KeyInputHandler` gets each
  # key (releases included) through `Router#key` before focus navigation;
  # keys it leaves go on to `on_unhandled_key` and *devices* like any other
  # unclaimed key, and ⌘/Ctrl-C, -X and -V it leaves reach its clipboard
  # methods.
  class GLFWInput
    @closed = false
    @focused = true
    @gamepad = Garnet::Input::Gamepad.new
    @generation : UInt64?
    @applied_cursor = CursorShape::Arrow
    @cursors = {} of CursorShape => ::GLFW::Cursor
    @keys = Garnet::Input::DigitalRoute(::GLFW::Key).new

    # Installs input callbacks on *window* and dispatches events through *router*.
    #
    # The adapter takes over the corresponding GLFW callback slots. Close it
    # before closing the window to clear the callbacks and restore the original cursor.
    def initialize(@window : ::GLFW::Window, @router : Router, @escape_closes : Bool = true,
                   *, @on_unhandled_key : Proc(::GLFW::Key, ::GLFW::Action, ::GLFW::Modifiers, Nil)? = nil,
                   @actions : Garnet::Input::Actions? = nil, @keyboard_device : Int32 = 0,
                   @on_blur : Proc(Nil)? = nil,
                   @on_unhandled_scroll : Proc(Float32, Float32, Float32, Nil)? = nil,
                   @devices : Garnet::Input::Devices? = nil,
                   @on_unhandled_drop : Proc(Array(String), Float32, Float32, Nil)? = nil)
      @base_cursor = @window.cursor
      @window.on_cursor_position do |x, y|
        @router.move(x.to_f32, y.to_f32)
        sync_cursor
      end
      @window.on_mouse_button do |button, action, mods|
        x, y = @window.cursor_position
        mouse_button_event(button, action, mods, x.to_f32, y.to_f32)
      end
      @window.on_scroll do |horizontal, vertical|
        x, y = @window.cursor_position
        delta = (-vertical * 36).to_f32
        delta_x = (-horizontal * 36).to_f32
        consumed = @router.wheel(x.to_f32, y.to_f32, delta, delta_x)
        @on_unhandled_scroll.try &.call(x.to_f32, y.to_f32, delta - consumed) if delta != consumed
      end
      @window.on_focus do |focused|
        @focused = focused
        @devices.try &.focus(focused)
        unless focused
          @router.modifiers = Garnet::Input::Modifiers::None
          @gamepad.sample(nil, nil)
          @router.blur
          release_forwarded_keys
          @on_blur.try &.call
        end
        sync_cursor
      end
      @window.on_cursor_enter do |entered|
        @router.move(-1_f32, -1_f32) unless entered
        sync_cursor
      end
      @window.on_char do |character|
        next if character.ord < 32 || character.ord == 127
        next if character == ' ' && (@window.key(::GLFW::Key::LeftControl).press? || @window.key(::GLFW::Key::RightControl).press?)
        begin
          @router.text_input(character.to_s)
        rescue TextInputError
          # An insertion can exceed the field's configured limit.
        end
      end
      @window.on_key { |key, _, action, mods| key_event(key, action, mods) }
      @window.on_drop do |paths|
        x, y = @window.cursor_position
        drop_event(paths, x.to_f32, y.to_f32)
      end
    end

    # Routes files dropped from the OS at window position (*x*, *y*): the
    # `UI::Droppable` under the pointer that accepts
    # `UI::DragPayload::FILES` gets a `Drop` event with their paths (see
    # `Router#drop_files`). Paths nothing takes go to *on_unhandled_drop*.
    # The native callback calls it; specs can too.
    def drop_event(paths : Array(String), x : Float32, y : Float32) : Nil
      return if @closed || paths.empty?
      @router.move(x, y)
      return if @router.drop_files(paths)
      @on_unhandled_drop.try &.call(paths, x, y)
    end

    # Routes mouse button *button* at window position (*x*, *y*). The
    # native callback calls it; specs and recorded input can too. Every
    # button reaches the router (`Router#down`/`#up` with its
    # `Garnet::Input::MouseButton`): the primary one presses and clicks,
    # and the others go to the UI event listeners that ask for them, such
    # as a right- or middle-drag camera. A right press also opens a context
    # menu unless a listener prevents it.
    def mouse_button_event(button : ::GLFW::MouseButton, action : ::GLFW::Action, mods : ::GLFW::Modifiers,
                           x : Float32, y : Float32) : Nil
      return if @closed
      return if action.repeat?
      @router.modifiers = Garnet::Input::Modifiers.new(mods.value)
      # GLFW numbers buttons as Garnet::Input does: 1 left, 2 right, 3 middle, then 4 to 8.
      routed = Garnet::Input::MouseButton.from_value?(button.value) || return
      @router.move(x, y)
      if action.press?
        @router.down(button: routed)
      else
        @router.up(button: routed)
      end
      sync_cursor
    end

    # The same entry point accepts native callbacks and recorded key events.
    def key_event(key : ::GLFW::Key, action : ::GLFW::Action, mods : ::GLFW::Modifiers) : Nil
      return if @closed
      transition = if action.release?
                     Garnet::Input::Transition::Release
                   elsif action.press?
                     Garnet::Input::Transition::Press
                   else
                     Garnet::Input::Transition::Repeat
                   end
      neutral = Garnet::Input::Key.from_value?(key.value)
      reported = Garnet::Input::Modifiers.new(mods.value)
      @router.modifiers = neutral ? UI.track_modifiers(reported, neutral, transition) : reported
      # Releases are never withheld, but a focused canvas still sees them.
      if transition.release? && neutral && @focused && @router.key_focused?
        @router.key(KeyStroke.new(neutral, transition, @router.modifiers))
      end
      if @keys.forward?(key, transition) { !@focused || dispatch(key, action, mods) || @router.captures_keyboard? }
        @actions.try &.button(Garnet::Input::Control.new(:key, key.value, @keyboard_device), transition)
        forward_key(key, transition, mods)
        @on_unhandled_key.try &.call(key, action, mods)
      end
    end

    private def forward_key(key : ::GLFW::Key, transition : Garnet::Input::Transition, mods : ::GLFW::Modifiers) : Nil
      if (devices = @devices) && (neutral = Garnet::Input::Key.from_value?(key.value))
        devices.key(neutral, transition, Garnet::Input::Modifiers.new(mods.value))
      end
    end

    # Present the new input geometry and apply its hover/capture cursor.
    def present(frame : Frame) : Nil
      @router.present(frame)
      sync_cursor
    end

    # Call once per frame for the application-selected mapped controller.
    def poll_gamepad(joystick : ::GLFW::Joystick) : Nil
      generation = ::GLFW.session.joystick_generation(joystick.id)
      @gamepad.sample(nil, nil) if @generation != generation
      @generation = generation
      sample = joystick.gamepad_state.try { |state| Garnet::Input::GamepadSample.mapped(state.buttons, state.axes) }
      @gamepad.sample(joystick.id, sample, focused: @focused)
      route_gamepad(@gamepad)
    end

    def route_gamepad(pad : Garnet::Input::Gamepad) : Nil
      @router.route_gamepad(pad) if @focused && !@closed
    end

    def close : Nil
      return if @closed
      @closed = true
      @window.clear_key_callback
      @window.clear_char_callback
      @window.clear_cursor_enter_callback
      @window.clear_focus_callback
      @window.clear_scroll_callback
      @window.clear_mouse_button_callback
      @window.clear_cursor_position_callback
      @window.clear_drop_callback
      @window.cursor = @base_cursor
      @cursors.each_value(&.close)
      @cursors.clear
      release_forwarded_keys
    end

    # Reports whether `#close` has run.
    def closed? : Bool
      @closed
    end

    private def sync_cursor : Nil
      shape = @router.cursor
      return if shape == @applied_cursor
      @window.cursor = if shape.arrow?
                         @base_cursor
                       else
                         @cursors[shape] ||= begin
                           native = case shape
                                    in .arrow?             then ::GLFW::CursorShape::Arrow
                                    in .hand?              then ::GLFW::CursorShape::PointingHand
                                    in .text?              then ::GLFW::CursorShape::Ibeam
                                    in .crosshair?         then ::GLFW::CursorShape::Crosshair
                                    in .resize_horizontal? then ::GLFW::CursorShape::ResizeEw
                                    in .resize_vertical?   then ::GLFW::CursorShape::ResizeNs
                                    in .move?              then ::GLFW::CursorShape::ResizeAll
                                    in .forbidden?         then ::GLFW::CursorShape::NotAllowed
                                    end
                           ::GLFW::Cursor.new(native)
                         end
                       end
      @applied_cursor = shape
    end

    private def release_forwarded_keys : Nil
      keys = @keys.cancel
      keys.each do |key|
        @actions.try &.button(Garnet::Input::Control.new(:key, key.value, @keyboard_device), false)
        forward_key(key, :release, ::GLFW::Modifiers::None)
        @on_unhandled_key.try &.call(key, ::GLFW::Action::Release, ::GLFW::Modifiers::None)
      end
    end

    private def dispatch(key : ::GLFW::Key, action : ::GLFW::Action, mods : ::GLFW::Modifiers) : Bool
      shift = mods.includes?(::GLFW::Modifiers::Shift)
      alt = mods.includes?(::GLFW::Modifiers::Alt)
      ctrl = mods.includes?(::GLFW::Modifiers::Control)
      super_key = mods.includes?(::GLFW::Modifiers::Super)
      shortcut = super_key || ctrl
      return true if canvas_key(key, action, shortcut)
      if @router.editing_text?
        if action.release?
          return false
        end
        if ctrl && key.space?
          return @router.text_command(TextCommand::Complete) if action.press?
          return true
        end
        if shortcut
          return true if !action.press? && (key.c? || key.x? || key.v? || key.s? || key.slash? || key.d?)
          case key
          when .c? then return @router.copy_text { |value| @window.clipboard = value }
          when .x? then return @router.cut_text { |value| @window.clipboard = value }
          when .v?
            if text = clipboard_text
              begin
                @router.text_input(text)
              rescue TextInputError
                # A single-line field may reject the paste without changing its selection.
              end
            end
            return true
          when .z?     then return @router.text_command(shift ? TextCommand::Redo : TextCommand::Undo)
          when .y?     then return @router.text_command(:redo)
          when .s?     then return @router.text_command(TextCommand::Save)
          when .slash? then return @router.text_command(TextCommand::ToggleComment)
          when .d?     then return @router.text_command(TextCommand::DuplicateLine)
          else
          end
        end
        if key.tab?
          return @router.tab(shift)
        end
      end
      command = case key
                when .left?
                  if super_key
                    TextCommand::Home
                  elsif alt || ctrl
                    TextCommand::WordLeft
                  else
                    TextCommand::Left
                  end
                when .right?
                  if super_key
                    TextCommand::End
                  elsif alt || ctrl
                    TextCommand::WordRight
                  else
                    TextCommand::Right
                  end
                when .up?
                  super_key ? TextCommand::DocumentStart : TextCommand::Up
                when .down?
                  super_key ? TextCommand::DocumentEnd : TextCommand::Down
                when .page_up?   then TextCommand::PageUp
                when .page_down? then TextCommand::PageDown
                when .enter?     then TextCommand::Newline
                when .home?      then shortcut ? TextCommand::DocumentStart : TextCommand::Home
                when .end?       then shortcut ? TextCommand::DocumentEnd : TextCommand::End
                when .backspace? then TextCommand::Backspace
                when .delete?    then TextCommand::Delete
                when .a?
                  TextCommand::SelectAll if shortcut
                end
      return true if command && !action.release? && @router.text_command(command, extend_selection: shift)
      return false unless action.press?
      case key
      when .tab?   then @router.tab(shift)
      when .enter? then @router.activate; true
      when .space?
        @router.activate unless @router.editing_text?
        true
      when .escape?
        return true if @router.escape
        return true if @router.editing_text?
        @window.should_close = true if @escape_closes
        @escape_closes
      when .menu?  then @router.context_menu(keyboard: true)
      when .left?  then @router.navigate(:left)
      when .right? then @router.navigate(:right)
      when .up?    then @router.navigate(:up)
      when .down?  then @router.navigate(:down)
      else              false
      end
    end

    # Offers a key to a focused `KeyInputHandler`, then its clipboard
    # methods for an unclaimed ⌘/Ctrl-C, -X or -V press.
    private def canvas_key(key : ::GLFW::Key, action : ::GLFW::Action, shortcut : Bool) : Bool
      return false if action.release? || !@router.key_focused?
      neutral = Garnet::Input::Key.from_value?(key.value) || return false
      transition = action.press? ? Garnet::Input::Transition::Press : Garnet::Input::Transition::Repeat
      return true if @router.key(KeyStroke.new(neutral, transition, @router.modifiers))
      return false unless shortcut && action.press?
      case key
      when .c? then @router.copy_text { |value| @window.clipboard = value }
      when .x? then @router.cut_text { |value| @window.clipboard = value }
      when .v? then !!(text = clipboard_text) && @router.paste_text(text)
      else          false
      end
    end

    private def clipboard_text : String?
      @window.clipboard
    rescue error : ::GLFW::Error
      raise error unless error.code == LibGLFW::FORMAT_UNAVAILABLE
      nil
    end
  end
end
