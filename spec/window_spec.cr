require "spec"
require "../src/garnet-ui-glfw"

# Drives the adapter against a real, hidden GLFW window (no client API, so no
# GL driver is needed): hover cursors become native GLFW cursors and closing
# the adapter restores the window's own cursor.
it "applies UI hover cursors to a real GLFW window and restores them on close" do
  GLFW.run do
    GLFW.window_hint(GLFW::WindowHint::ClientAPI, GLFW::ClientAPI::None)
    GLFW.window_hint(GLFW::WindowHint::Visible, false)
    window = GLFW::Window.new(200, 120, "garnet-ui-glfw spec")
    begin
      button = Garnet::UI::Widgets.button
      button << Garnet::UI::CursorHint.new(:hand)
      ui = Garnet::UI::Root.new(button)
      router = Garnet::UI::Router.new
      input = Garnet::UI::GLFWInput.new(window, router)
      window.cursor.should be_nil

      frame = ui.layout(200_f32, 120_f32)
      input.present(frame)
      window.cursor.should be_nil

      router.move(5_f32, 5_f32)
      input.present(frame)
      router.cursor.should eq(Garnet::UI::CursorShape::Hand)
      hand = window.cursor
      hand.should_not be_nil

      # The same shape reuses the cursor it created.
      router.move(6_f32, 6_f32)
      input.present(frame)
      window.cursor.should be(hand)

      input.close
      input.closed?.should be_true
      window.cursor.should be_nil
      ui.close
      router.close
    ensure
      window.close
    end
  end
end

it "routes files dropped from the OS to the drop target under the pointer" do
  GLFW.run do
    GLFW.window_hint(GLFW::WindowHint::ClientAPI, GLFW::ClientAPI::None)
    GLFW.window_hint(GLFW::WindowHint::Visible, false)
    window = GLFW::Window.new(200, 120, "garnet-ui-glfw drop spec")
    begin
      root = Garnet::UI::Widgets.panel(Garnet::UI::Style.new(layout: Garnet::Layout::Style.new(width: 200, height: 120, direction: :row)))
      target = Garnet::UI::Widgets.button(style: Garnet::UI::Style.new(layout: Garnet::Layout::Style.new(width: 100, height: 120)))
      target << Garnet::UI::Droppable.new([Garnet::UI::DragPayload::FILES])
      root << target
      root << Garnet::UI::Widgets.button(style: Garnet::UI::Style.new(layout: Garnet::Layout::Style.new(width: 100, height: 120)))
      dropped = [] of String
      target[Garnet::UI::Interactive].state.on(:drop) { |event| dropped.concat(event.payload.try(&.items) || [] of String) }
      unhandled = [] of String
      ui = Garnet::UI::Root.new(root)
      router = Garnet::UI::Router.new
      input = Garnet::UI::GLFWInput.new(window, router,
        on_unhandled_drop: ->(paths : Array(String), _x : Float32, _y : Float32) { unhandled.concat(paths); nil })
      input.present(ui.layout(200_f32, 120_f32))

      input.drop_event(["/tmp/a.png"], 50_f32, 60_f32)
      dropped.should eq(["/tmp/a.png"])
      input.drop_event(["/tmp/b.png"], 150_f32, 60_f32)
      unhandled.should eq(["/tmp/b.png"])
      input.close
      ui.close
      router.close
    ensure
      window.close
    end
  end
end
