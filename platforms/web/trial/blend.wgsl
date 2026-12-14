@group(0) @binding(0) var src: texture_2d<f32>;
@vertex fn vs(@builtin(vertex_index) i:u32)->@builtin(position) vec4f {
    var v = array(vec2f(-1,-1), vec2f(3,-1), vec2f(-1,3));
    return vec4f(v[i],0,1);
}
@fragment fn fs(@builtin(position) p:vec4f)->@location(0) vec4f {
    return textureLoad(src,vec2i(p.xy)%vec2i(textureDimensions(src)),0);
}
