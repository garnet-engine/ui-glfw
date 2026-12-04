require "spec"
require "../src/garnet-ui-glfw"

private class SpecCanvas
  include Garnet::UI::KeyInputHandler

  getter strokes = [] of Garnet::UI::KeyStroke

  def handle_key(stroke : Garnet::UI::KeyStroke) : Bool
    strokes << stroke
    stroke.key.delete?
  end

  def copy_selection(&write : String ->) : Bool
    write.call("graph nodes")
    true
  end
end

private def with_window(&)
  GLFW.run do
    GLFW.window_hint(GLFW::WindowHint::ClientAPI, GLFW::ClientAPI::None)
    GLFW.window_hint(GLFW::WindowHint::Visible, false)
    window = GLFW::Window.new(200, 120, "garnet-ui-glfw keys spec")
    begin
      yield window
    ensure
      window.close
    end
  end
end

it "routes keys to a focused canvas first and forwards the ones it leaves" do
  with_window do |window|
    canvas = SpecCanvas.new
    entity = Garnet::UI::Widgets.button
    entity << Garnet::UI::KeyInputHost.new(canvas)
    ui = Garnet::UI::Root.new(entity)
    router = Garnet::UI::Router.new
    devices = Garnet::Input::Devices.new
    unhandled = [] of GLFW::Key
    input = Garnet::UI::GLFWInput.new(window, router, devices: devices,
      on_unhandled_key: ->(key : GLFW::Key, _action : GLFW::Action, _mods : GLFW::Modifiers) { unhandled << key; nil })
    input.present(ui.layout(200_f32, 120_f32))
    router.focus_entity(entity).should be_true

    input.key_event(GLFW::Key::LeftShift, GLFW::Action::Press, GLFW::Modifiers::None)
    router.modifiers.should eq(Garnet::Input::Modifiers::Shift)
    input.key_event(GLFW::Key::Delete, GLFW::Action::Press, GLFW::Modifiers::Shift)
    input.key_event(GLFW::Key::Delete, GLFW::Action::Release, GLFW::Modifiers::Shift)
    input.key_event(GLFW::Key::S, GLFW::Action::Press, GLFW::Modifiers::Shift)
    canvas.strokes.map { |stroke| {stroke.key, stroke.transition, stroke.shift?} }.should eq([
      {Garnet::Input::Key::LeftShift, Garnet::Input::Transition::Press, true},
      {Garnet::Input::Key::Delete, Garnet::Input::Transition::Press, true},
      {Garnet::Input::Key::Delete, Garnet::Input::Transition::Release, true},
      {Garnet::Input::Key::S, Garnet::Input::Transition::Press, true},
    ])
    unhandled.should eq([GLFW::Key::LeftShift, GLFW::Key::S])
    devices.update
    devices.keyboard.pressed?(Garnet::Input::Key::S).should be_true
    devices.keyboard.pressed?(Garnet::Input::Key::Delete).should be_false

    command = {% if flag?(:darwin) %} GLFW::Modifiers::Super {% else %} GLFW::Modifiers::Control {% end %}
    input.key_event(GLFW::Key::C, GLFW::Action::Press, command)
    window.clipboard.should eq("graph nodes")
    unhandled.should_not contain(GLFW::Key::C)

    input.close
    ui.close
    router.close
  end
end

it "hands the modifiers GLFW reports to pointer events" do
  with_window do |window|
    button = Garnet::UI::Widgets.button
    ui = Garnet::UI::Root.new(button)
    router = Garnet::UI::Router.new
    seen = [] of Garnet::Input::Modifiers
    button[Garnet::UI::Interactive].state.on(:pointer_down) { |event| seen << event.modifiers }
    input = Garnet::UI::GLFWInput.new(window, router)
    input.present(ui.layout(200_f32, 120_f32))
    input.mouse_button_event(GLFW::MouseButton::Button1, GLFW::Action::Press, GLFW::Modifiers::Alt | GLFW::Modifiers::Shift, 5_f32, 5_f32)
    seen.should eq([Garnet::Input::Modifiers::Alt | Garnet::Input::Modifiers::Shift])
    input.close
    ui.close
    router.close
  end
end

it "routes the right and middle buttons to UI listeners that ask for them" do
  with_window do |window|
    button = Garnet::UI::Widgets.button
    ui = Garnet::UI::Root.new(button)
    router = Garnet::UI::Router.new
    seen = [] of String
    state = button[Garnet::UI::Interactive].state
    {Garnet::UI::EventKind::PointerDown, Garnet::UI::EventKind::PointerMove, Garnet::UI::EventKind::PointerUp,
     Garnet::UI::EventKind::ContextMenu}.each do |kind|
      state.on(kind, button: nil) { |event| seen << "#{kind} #{event.button}#{event.shift? ? " shift" : ""}" }
    end
    state.on(:pointer_down, button: :right, &.prevent_default)
    input = Garnet::UI::GLFWInput.new(window, router)
    input.present(ui.layout(200_f32, 120_f32))
    input.mouse_button_event(GLFW::MouseButton::Button2, GLFW::Action::Press, GLFW::Modifiers::None, 5_f32, 5_f32)
    router.move(20_f32, 10_f32)
    input.mouse_button_event(GLFW::MouseButton::Button2, GLFW::Action::Release, GLFW::Modifiers::None, 20_f32, 10_f32)
    input.mouse_button_event(GLFW::MouseButton::Button3, GLFW::Action::Press, GLFW::Modifiers::Shift, 20_f32, 10_f32)
    input.mouse_button_event(GLFW::MouseButton::Button3, GLFW::Action::Release, GLFW::Modifiers::Shift, 20_f32, 10_f32)
    seen.should eq(["PointerMove Left", "PointerDown Right", "PointerMove Right", "PointerMove Right", "PointerUp Right",
                    "PointerMove Left shift", "PointerDown Middle shift", "PointerMove Middle shift", "PointerUp Middle shift"])
    input.close
    ui.close
    router.close
  end
end
