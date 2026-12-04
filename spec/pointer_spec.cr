require "spec"
require "../src/garnet-ui-glfw"

private alias I = Garnet::Input

private def with_window(&)
  GLFW.run do
    GLFW.window_hint(GLFW::WindowHint::ClientAPI, GLFW::ClientAPI::None)
    GLFW.window_hint(GLFW::WindowHint::Visible, false)
    window = GLFW::Window.new(200, 120, "garnet-ui-glfw pointer spec")
    begin
      yield window
    ensure
      window.close
    end
  end
end

# A button filling the window, recording each pointer event's device.
private def with_button(pen : Bool = false, devices : I::Devices? = nil, &)
  with_window do |window|
    button = Garnet::UI::Widgets.button
    ui = Garnet::UI::Root.new(button)
    router = Garnet::UI::Router.new
    seen = [] of Tuple(Garnet::UI::EventKind, I::PointerInfo)
    state = button[Garnet::UI::Interactive].state
    {Garnet::UI::EventKind::PointerDown, Garnet::UI::EventKind::PointerMove, Garnet::UI::EventKind::PointerUp}.each do |kind|
      state.on(kind) { |event| seen << {kind, event.pointer} }
    end
    input = Garnet::UI::GLFWInput.new(window, router, pen: pen, devices: devices)
    input.present(ui.layout(200_f32, 120_f32))
    begin
      yield window, router, input, seen
    ensure
      input.close
      ui.close
      router.close
    end
  end
end

describe Garnet::UI::GLFWInput do
  it "gives a mouse pressure 1 while its left button is held" do
    with_button do |_, _, input, seen|
      input.mouse_button_event(GLFW::MouseButton::Button1, GLFW::Action::Press, GLFW::Modifiers::None, 5_f32, 5_f32)
      input.mouse_button_event(GLFW::MouseButton::Button1, GLFW::Action::Release, GLFW::Modifiers::None, 6_f32, 5_f32)
      seen.map { |(kind, info)| {kind, info.type, info.pressure} }.should eq([
        {Garnet::UI::EventKind::PointerMove, I::PointerType::Mouse, 1_f32},
        {Garnet::UI::EventKind::PointerDown, I::PointerType::Mouse, 1_f32},
        {Garnet::UI::EventKind::PointerMove, I::PointerType::Mouse, 0_f32},
        {Garnet::UI::EventKind::PointerUp, I::PointerType::Mouse, 0_f32},
      ])
      # The right button leaves a mouse's pressure alone.
      input.mouse_button_event(GLFW::MouseButton::Button2, GLFW::Action::Press, GLFW::Modifiers::None, 6_f32, 5_f32)
      input.pointer_info.pressure.should eq(0_f32)
    end
  end

  it "passes pen samples to the router, pressure-only changes as zero-delta moves and exits as out-of-range moves" do
    with_button do |_, router, input, seen|
      pen = I::PointerInfo.pen(0.5, 30, -45)
      # The hook reports the sample just before GLFW's press.
      input.pen_sample(pen, 5.0, 5.0)
      seen.should be_empty # off GLFW's cursor position: GLFW reports the move itself
      input.mouse_button_event(GLFW::MouseButton::Button1, GLFW::Action::Press, GLFW::Modifiers::None, 5_f32, 5_f32)
      seen.map(&.[1]).should eq([pen, pen])
      router.pointer.should eq(pen)
      seen.clear
      # Pressure changes without movement: GLFW would drop the move.
      harder = pen.copy_with(pressure: 0.9_f32)
      input.pen_sample(harder, 5.0, 5.0)
      seen.should eq([{Garnet::UI::EventKind::PointerMove, harder}])
      seen.clear
      # A native event GLFW never sees is fed regardless.
      input.pen_sample(pen, 7.0, 5.0, force: true)
      seen.should eq([{Garnet::UI::EventKind::PointerMove, pen}])
      seen.clear
      input.mouse_button_event(GLFW::MouseButton::Button1, GLFW::Action::Release, GLFW::Modifiers::None, 7_f32, 5_f32)
      input.pen_left
      seen.map(&.[0]).should eq([Garnet::UI::EventKind::PointerMove, Garnet::UI::EventKind::PointerUp,
                                 Garnet::UI::EventKind::PointerMove])
      left = seen.last[1]
      left.type.pen?.should be_true
      left.in_range?.should be_false
      left.pressure.should eq(0_f32)
      input.pointer_info.should eq(I::PointerInfo::MOUSE)
      # A mouse event clears the pen.
      input.pen_sample(pen)
      input.pen_sample(nil)
      input.pointer_info.type.mouse?.should be_true
    end
  end

  it "installs the platform's pen hook by default and removes it on close" do
    with_window do |window|
      router = Garnet::UI::Router.new
      input = Garnet::UI::GLFWInput.new(window, router)
      {% if flag?(:win32) %}
        # The hook subclasses the window procedure; GLFW's mouse input still arrives.
        LibUIPenSpec.send_message(window.win32_window, 0x0200_u32, 0_u64, (30_i64 << 16) | 20_i64)
        GLFW.poll_events
        router.pointer.type.mouse?.should be_true
      {% end %}
      input.close
      input.close
      {% if flag?(:win32) %}
        LibUIPenSpec.send_message(window.win32_window, 0x0200_u32, 0_u64, (31_i64 << 16) | 21_i64)
        GLFW.poll_events
      {% end %}
      router.close
    end
  end

  it "re-reads held modifiers when focus returns" do
    devices = I::Devices.new
    with_button(devices: devices) do |_, router, input, _|
      input.key_event(GLFW::Key::LeftShift, GLFW::Action::Press, GLFW::Modifiers::Shift | GLFW::Modifiers::CapsLock)
      router.modifiers.should eq(I::Modifiers::Shift | I::Modifiers::CapsLock)
      input.focus_event(false)
      router.modifiers.should eq(I::Modifiers::CapsLock)
      devices.update
      devices.focused?.should be_false
      # Shift was released and Alt and right Super pressed while unfocused.
      held = {GLFW::Key::LeftAlt, GLFW::Key::RightSuper}
      input.resync_modifiers { |key| held.includes?(key) }
      router.modifiers.should eq(I::Modifiers::Alt | I::Modifiers::Super | I::Modifiers::CapsLock)
      # Regaining focus reads the real key state: nothing is held in a hidden window.
      input.focus_event(true)
      router.modifiers.should eq(I::Modifiers::CapsLock)
      devices.update
      devices.focused?.should be_true
    end
  end
end

{% if flag?(:win32) %}
  lib LibUIPenSpec
    fun send_message = SendMessageW(hwnd : Void*, message : UInt32, wparam : UInt64, lparam : Int64) : Int64
  end
{% end %}
