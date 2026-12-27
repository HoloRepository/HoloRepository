// The shaders that find the organ under the pointer in the 3D view (see `pickModelOrgan` in viewer.js). The model
// is drawn organ by organ, and each pixel gets the organ's label and the point hit, in mm.
//
// They use no flat (per-triangle) values, such as the number of the vertex drawn. With one, WebKit's Metal drawing
// copies the model's whole list of triangles for each organ drawn, and keeps the copies: on a big result that was
// several GB the first time an organ was looked up, macOS stopped the page, and the viewer reloaded.

export const PICK_VERTEX_SHADER = `#version 300 es
  layout(location = 0) in vec3 position;
  uniform mat4 mvp;
  out highp vec3 mm;
  void main() {
    mm = position;
    gl_Position = mvp * vec4(position, 1.0);
  }`

export const PICK_FRAGMENT_SHADER = `#version 300 es
  uniform highp uint organ;
  in highp vec3 mm;
  out highp uvec4 hit;
  void main() { hit = uvec4(organ, floatBitsToUint(mm)); }`
