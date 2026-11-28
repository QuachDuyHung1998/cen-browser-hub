(async () => {
    function hash(values) {
        let result = 2166136261;
        for (const value of values) result = Math.imul(result ^ value, 16777619);
        return (result >>> 0).toString(16).padStart(8, '0');
    }
    function hashText(value) {
        return hash(new TextEncoder().encode(value));
    }
    const canvas = document.createElement('canvas');
    canvas.width = 320;
    canvas.height = 80;
    const context = canvas.getContext('2d');
    const gradient = context.createLinearGradient(0, 0, 320, 80);
    gradient.addColorStop(0, '#129abc');
    gradient.addColorStop(1, '#f07a21');
    context.fillStyle = gradient;
    context.fillRect(0, 0, 320, 80);
    context.font = '19px Arial';
    context.fillStyle = '#314159';
    context.fillText('Cen Browser Hub fingerprint 0123456789', 7, 37);
    const canvasHash = hashText(canvas.toDataURL());

    const graphics = document.createElement('canvas');
    graphics.width = 64;
    graphics.height = 64;
    const gl = graphics.getContext('webgl');
    if (!gl) throw new Error('WebGL unavailable');
    function shader(kind, source) {
        const result = gl.createShader(kind);
        gl.shaderSource(result, source);
        gl.compileShader(result);
        if (!gl.getShaderParameter(result, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(result));
        return result;
    }
    const program = gl.createProgram();
    gl.attachShader(program, shader(gl.VERTEX_SHADER, 'attribute vec2 p; void main(){gl_Position=vec4(p,0.,1.);}'));
    gl.attachShader(program, shader(gl.FRAGMENT_SHADER, 'precision mediump float; void main(){gl_FragColor=vec4(gl_FragCoord.xy/64.,.37,1.);}'));
    gl.linkProgram(program);
    if (!gl.getProgramParameter(program, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(program));
    gl.useProgram(program);
    gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1,-1,1,-1,0,1]), gl.STATIC_DRAW);
    const position = gl.getAttribLocation(program, 'p');
    gl.vertexAttribPointer(position, 2, gl.FLOAT, false, 0, 0);
    gl.enableVertexAttribArray(position);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
    const pixels = new Uint8Array(64 * 64 * 4);
    gl.readPixels(0, 0, 64, 64, gl.RGBA, gl.UNSIGNED_BYTE, pixels);
    const debug = gl.getExtension('WEBGL_debug_renderer_info');
    const renderer = debug ? gl.getParameter(debug.UNMASKED_RENDERER_WEBGL) : gl.getParameter(gl.RENDERER);

    const audio = new OfflineAudioContext(1, 44100, 44100);
    const oscillator = audio.createOscillator();
    oscillator.type = 'triangle';
    oscillator.frequency.value = 10000;
    const compressor = audio.createDynamicsCompressor();
    oscillator.connect(compressor);
    compressor.connect(audio.destination);
    oscillator.start(0);
    const rendered = await audio.startRendering();
    const audioHash = hash(new Uint8Array(rendered.getChannelData(0).buffer));

    const element = document.createElement('span');
    element.textContent = 'Cen Browser Hub deterministic measurement 0123456789';
    element.style.cssText = 'position:absolute;left:17.25px;top:23.5px;font:17px Arial;transform:rotate(3deg);white-space:nowrap';
    document.body.append(element);
    await document.fonts.ready;
    const measurements = [];
    for (let index = 0; index < 12; index++) {
        element.style.fontSize = (11.125 + index * 1.375) + 'px';
        element.style.transform = 'rotate(' + (index * 3.75) + 'deg) scale(1.017)';
        const range = document.createRange();
        range.selectNodeContents(element);
        measurements.push({
            element: [...element.getClientRects()].map(rect => rect.toJSON()),
            bounds: element.getBoundingClientRect().toJSON(),
            range: [...range.getClientRects()].map(rect => rect.toJSON()),
            rangeBounds: range.getBoundingClientRect().toJSON()
        });
    }
    const rects = hashText(JSON.stringify(measurements));
    element.remove();
    const fonts = ['Arial', 'Times New Roman', 'Courier New', 'Helvetica', 'Verdana'].map(font => {
        context.font = '20px "' + font + '"';
        return [font, context.measureText('mmmmmmmmmmlli0123').width];
    });
    return {
        canvas: canvasHash,
        webgl: hash(pixels),
        renderer,
        audio: audioHash,
        rects,
        fonts: hashText(JSON.stringify(fonts)),
        platform: navigator.platform,
        cores: String(navigator.hardwareConcurrency),
        webdriver: String(navigator.webdriver),
        language: navigator.language,
        timezone: Intl.DateTimeFormat().resolvedOptions().timeZone,
        userAgent: navigator.userAgent,
        brands: JSON.stringify(navigator.userAgentData?.brands || [])
    };
})()
