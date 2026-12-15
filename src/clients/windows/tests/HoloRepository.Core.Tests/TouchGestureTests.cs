using HoloRepository.Core.Input;

namespace HoloRepository.Core.Tests;

public class TouchGestureTests
{
    [Fact]
    public void One_finger_moves_by_as_much_as_it_moved()
    {
        var touch = new TouchGesture();
        touch.Down(7, 100, 100);
        Assert.Equal(new TouchChange(1, 0.5, -2, 1), touch.Move(7, 100.5, 98));
        Assert.Equal(new TouchChange(1, 9.5, 0, 1), touch.Move(7, 110, 98));
    }

    [Fact]
    public void Two_fingers_twice_as_far_apart_zoom_to_twice_the_size()
    {
        var touch = new TouchGesture();
        touch.Down(1, 100, 100);
        touch.Down(2, 200, 100);
        double zoom = touch.Move(1, 50, 100).Zoom * touch.Move(2, 250, 100).Zoom;
        Assert.Equal(2, zoom, 6);
    }

    [Fact]
    public void Two_fingers_dragged_together_move_by_the_distance_between_their_middles()
    {
        var touch = new TouchGesture();
        touch.Down(1, 100, 100);
        touch.Down(2, 200, 100);
        TouchChange a = touch.Move(1, 100, 130), b = touch.Move(2, 200, 130);
        Assert.Equal(2, a.Fingers);
        Assert.Equal(30, a.Y + b.Y, 6);
        Assert.Equal(1, a.Zoom * b.Zoom, 6);
    }

    [Fact]
    public void Lifting_or_adding_a_finger_does_not_make_the_view_jump()
    {
        var touch = new TouchGesture();
        touch.Down(1, 100, 100);
        touch.Down(2, 300, 100);
        touch.Up(1);
        Assert.Equal(new TouchChange(1, 1, 0, 1), touch.Move(2, 301, 100));
        touch.Down(3, 0, 0);
        Assert.Equal(new TouchChange(2, 0, 0.5, 1), touch.Move(2, 301, 101) with { Zoom = 1 });
        touch.Up(2);
        touch.Up(3);
        Assert.False(touch.Active);
    }

    [Fact]
    public void A_third_finger_and_an_unknown_one_are_ignored()
    {
        var touch = new TouchGesture();
        touch.Down(1, 0, 0);
        touch.Down(2, 100, 0);
        touch.Down(3, 50, 50);
        Assert.Equal(TouchChange.None, touch.Move(3, 90, 90));
        Assert.Equal(TouchChange.None, touch.Move(9, 10, 10));
    }

    [Fact]
    public void Fingers_in_the_same_place_do_not_zoom()
    {
        var touch = new TouchGesture();
        touch.Down(1, 50, 50);
        touch.Down(2, 50, 50);
        Assert.Equal(1, touch.Move(2, 80, 50).Zoom);
    }
}
