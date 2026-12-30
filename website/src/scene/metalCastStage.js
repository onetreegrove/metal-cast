import * as THREE from 'three';
import { RoomEnvironment } from 'three/examples/jsm/environments/RoomEnvironment.js';
import {
  createAndroidScreenTexture,
  createCompactDockTexture,
  createInspectorTexture,
} from './screenTexture.js';

/**
 * Builds a centered 2D rounded rectangle THREE.Shape for beveled 3D extrusion.
 */
function createRoundedRectShape(width, height, radius) {
  const s = new THREE.Shape();
  const x = -width / 2;
  const y = -height / 2;
  const r = Math.min(radius, width / 2, height / 2);
  s.moveTo(x + r, y);
  s.lineTo(x + width - r, y);
  s.quadraticCurveTo(x + width, y, x + width, y + r);
  s.lineTo(x + width, y + height - r);
  s.quadraticCurveTo(x + width, y + height, x + width - r, y + height);
  s.lineTo(x + r, y + height);
  s.quadraticCurveTo(x, y + height, x, y + height - r);
  s.lineTo(x, y + r);
  s.quadraticCurveTo(x, y, x + r, y);
  return s;
}

/**
 * Creates a sculpted Obsidian Titanium Android Phone 3D assembly.
 */
function createTitaniumPhone(screenTexture, { scale = 1, trimTint = 0x2b3344 } = {}) {
  const group = new THREE.Group();

  const bodyW = 1.62;
  const bodyH = 3.32;
  const bodyD = 0.14;
  const bodyShape = createRoundedRectShape(bodyW, bodyH, 0.22);

  const chassisGeo = new THREE.ExtrudeGeometry(bodyShape, {
    depth: bodyD,
    bevelEnabled: true,
    bevelSegments: 5,
    steps: 1,
    bevelSize: 0.035,
    bevelThickness: 0.035,
  });
  chassisGeo.center();

  const titaniumMat = new THREE.MeshPhysicalMaterial({
    color: 0x1a1e28,
    metalness: 0.92,
    roughness: 0.24,
    clearcoat: 0.65,
    clearcoatRoughness: 0.22,
    reflectivity: 0.9,
  });

  const chassis = new THREE.Mesh(chassisGeo, titaniumMat);
  group.add(chassis);

  // Subtle chamfered rim highlight
  const rimShape = createRoundedRectShape(bodyW + 0.015, bodyH + 0.015, 0.23);
  const rimGeo = new THREE.ExtrudeGeometry(rimShape, {
    depth: bodyD * 0.48,
    bevelEnabled: false,
  });
  rimGeo.center();
  const rimMat = new THREE.MeshStandardMaterial({
    color: trimTint,
    metalness: 0.95,
    roughness: 0.18,
  });
  const rim = new THREE.Mesh(rimGeo, rimMat);
  group.add(rim);

  // Side machined buttons (power + volume rocker)
  const btnMat = new THREE.MeshStandardMaterial({
    color: 0x454f64,
    metalness: 0.95,
    roughness: 0.2,
  });
  const volBtn = new THREE.Mesh(new THREE.BoxGeometry(0.045, 0.46, 0.055), btnMat);
  volBtn.position.set(bodyW / 2 + 0.035, 0.62, 0);
  group.add(volBtn);

  const pwrBtn = new THREE.Mesh(new THREE.BoxGeometry(0.045, 0.24, 0.055), btnMat);
  pwrBtn.position.set(bodyW / 2 + 0.035, 0.08, 0);
  group.add(pwrBtn);

  // Rear sapphire camera visor
  const visorMat = new THREE.MeshPhysicalMaterial({
    color: 0x12151d,
    metalness: 0.85,
    roughness: 0.15,
    clearcoat: 1.0,
  });
  const visor = new THREE.Mesh(new THREE.BoxGeometry(1.18, 0.32, 0.07), visorMat);
  visor.position.set(0, 1.02, -bodyD / 2 - 0.045);
  group.add(visor);

  // Front OLED Screen with live CanvasTexture
  const screenW = 1.48;
  const screenH = 3.14;
  const screenGeo = new THREE.PlaneGeometry(screenW, screenH);
  const screenMat = new THREE.MeshStandardMaterial({
    map: screenTexture,
    emissiveMap: screenTexture,
    emissive: new THREE.Color(0xffffff),
    emissiveIntensity: 0.92,
    roughness: 0.14,
    metalness: 0.05,
  });
  const screenMesh = new THREE.Mesh(screenGeo, screenMat);
  screenMesh.position.z = bodyD / 2 + 0.038;
  screenMesh.userData.interactiveScreen = true;
  group.add(screenMesh);

  // Thin specular glass coat in front of screen
  const glassGeo = new THREE.PlaneGeometry(screenW + 0.04, screenH + 0.04);
  const glassMat = new THREE.MeshPhysicalMaterial({
    color: 0xffffff,
    transparent: true,
    opacity: 0.08,
    roughness: 0.05,
    metalness: 0.1,
    clearcoat: 1.0,
    clearcoatRoughness: 0.06,
  });
  const glassMesh = new THREE.Mesh(glassGeo, glassMat);
  glassMesh.position.z = bodyD / 2 + 0.042;
  group.add(glassMesh);

  group.scale.setScalar(scale);
  return { group, screenMesh };
}

/**
 * Creates the floating 3D macOS MetalCast Mirror Window that morphs smoothly between
 * Workbench (5-tab Inspector), Compact (docked toolbar), and Immersive (frameless pill).
 */
function createMacMirrorWindow(screenTexture, inspectorTexture, compactDockTexture) {
  const root = new THREE.Group();

  // Main frameless mirror glass slab
  const mirrorW = 1.72;
  const mirrorH = 3.56;
  const slabShape = createRoundedRectShape(mirrorW, mirrorH, 0.2);
  const slabGeo = new THREE.ExtrudeGeometry(slabShape, {
    depth: 0.08,
    bevelEnabled: true,
    bevelSegments: 4,
    steps: 1,
    bevelSize: 0.025,
    bevelThickness: 0.025,
  });
  slabGeo.center();

  const slabMat = new THREE.MeshPhysicalMaterial({
    color: 0x161a24,
    metalness: 0.85,
    roughness: 0.2,
    clearcoat: 0.9,
    clearcoatRoughness: 0.12,
  });
  const slab = new THREE.Mesh(slabGeo, slabMat);
  root.add(slab);

  // Subtle glowing Metal frame border
  const borderShape = createRoundedRectShape(mirrorW + 0.05, mirrorH + 0.05, 0.22);
  const borderPoints = borderShape.getPoints(48);
  const borderGeo = new THREE.BufferGeometry().setFromPoints(
    borderPoints.map((p) => new THREE.Vector3(p.x, p.y, 0.065))
  );
  const borderMat = new THREE.LineBasicMaterial({
    color: 0x6bb4ff,
    transparent: true,
    opacity: 0.55,
  });
  const borderLine = new THREE.LineLoop(borderGeo, borderMat);
  root.add(borderLine);

  // macOS Titlebar chrome (fades/retracts in Immersive mode)
  const titlebarGroup = new THREE.Group();
  const titlebarGeo = new THREE.BoxGeometry(mirrorW - 0.12, 0.22, 0.02);
  const titlebarMat = new THREE.MeshStandardMaterial({
    color: 0x202532,
    roughness: 0.35,
    metalness: 0.5,
    transparent: true,
    opacity: 0.96,
  });
  const titlebar = new THREE.Mesh(titlebarGeo, titlebarMat);
  titlebar.position.set(0, mirrorH / 2 - 0.14, 0.056);
  titlebarGroup.add(titlebar);

  const trafficColors = [0xff5f57, 0xfebc2e, 0x28c840];
  trafficColors.forEach((hex, idx) => {
    const dot = new THREE.Mesh(
      new THREE.SphereGeometry(0.036, 16, 16),
      new THREE.MeshStandardMaterial({
        color: hex,
        emissive: hex,
        emissiveIntensity: 0.35,
        roughness: 0.2,
      })
    );
    dot.position.set(-mirrorW / 2 + 0.2 + idx * 0.11, mirrorH / 2 - 0.14, 0.072);
    titlebarGroup.add(dot);
  });
  root.add(titlebarGroup);

  // Mirrored Live Metal Surface
  const screenMesh = new THREE.Mesh(
    new THREE.PlaneGeometry(1.52, 3.16),
    new THREE.MeshStandardMaterial({
      map: screenTexture,
      emissiveMap: screenTexture,
      emissive: new THREE.Color(0xffffff),
      emissiveIntensity: 0.96,
      roughness: 0.12,
      metalness: 0.05,
    })
  );
  screenMesh.position.set(0, -0.07, 0.068);
  screenMesh.userData.interactiveScreen = true;
  root.add(screenMesh);

  // 1) Workbench 5-Tab Inspector Panel (slides out to the right in Workbench mode)
  const inspectorGroup = new THREE.Group();
  const inspW = 1.62;
  const inspH = 3.42;
  const inspShape = createRoundedRectShape(inspW, inspH, 0.16);
  const inspGeo = new THREE.ExtrudeGeometry(inspShape, {
    depth: 0.06,
    bevelEnabled: true,
    bevelSegments: 3,
    bevelSize: 0.02,
    bevelThickness: 0.02,
  });
  inspGeo.center();
  const inspBody = new THREE.Mesh(
    inspGeo,
    new THREE.MeshPhysicalMaterial({
      color: 0x151822,
      metalness: 0.78,
      roughness: 0.25,
      transparent: true,
      opacity: 0.96,
    })
  );
  inspectorGroup.add(inspBody);

  const inspScreen = new THREE.Mesh(
    new THREE.PlaneGeometry(inspW - 0.06, inspH - 0.08),
    new THREE.MeshStandardMaterial({
      map: inspectorTexture,
      emissiveMap: inspectorTexture,
      emissive: new THREE.Color(0xffffff),
      emissiveIntensity: 0.85,
      roughness: 0.25,
    })
  );
  inspScreen.position.z = 0.052;
  inspectorGroup.add(inspScreen);
  inspectorGroup.position.set(1.74, 0, -0.06);
  inspectorGroup.rotation.y = -0.14;
  root.add(inspectorGroup);

  // 2) Compact Mode Floating Right Dock (materializes in Compact mode)
  const compactDockGroup = new THREE.Group();
  const dockMesh = new THREE.Mesh(
    new THREE.PlaneGeometry(0.42, 2.52),
    new THREE.MeshStandardMaterial({
      map: compactDockTexture,
      emissiveMap: compactDockTexture,
      emissive: new THREE.Color(0xffffff),
      emissiveIntensity: 0.85,
      transparent: true,
      opacity: 0.96,
      roughness: 0.2,
    })
  );
  compactDockGroup.add(dockMesh);
  compactDockGroup.position.set(1.22, 0, 0.08);
  compactDockGroup.scale.set(0.001, 0.001, 0.001);
  root.add(compactDockGroup);

  // 3) Immersive Mode Top Hairline Capsule Pill
  const immersivePill = new THREE.Mesh(
    new THREE.CapsuleGeometry(0.032, 0.62, 8, 16),
    new THREE.MeshStandardMaterial({
      color: 0x93c5fd,
      emissive: 0x6bb4ff,
      emissiveIntensity: 1.1,
      roughness: 0.15,
      metalness: 0.5,
      transparent: true,
      opacity: 0,
    })
  );
  immersivePill.rotation.z = Math.PI / 2;
  immersivePill.position.set(0, mirrorH / 2 + 0.16, 0.08);
  root.add(immersivePill);

  return {
    root,
    screenMesh,
    titlebarGroup,
    inspectorGroup,
    compactDockGroup,
    immersivePill,
    borderMat,
  };
}

/**
 * Creates the custom GLSL Zero-Copy NV12 -> Metal photon bridge + animated particles.
 */
function createZeroCopyConduit() {
  const group = new THREE.Group();

  const curve = new THREE.CatmullRomCurve3([
    new THREE.Vector3(-1.35, 0.18, 0.12),
    new THREE.Vector3(-0.45, 0.42, 0.52),
    new THREE.Vector3(0.45, -0.16, 0.45),
    new THREE.Vector3(1.25, 0.05, 0.12),
  ]);

  // Volumetric shader ribbon tube
  const tubeGeo = new THREE.TubeGeometry(curve, 72, 0.045, 12, false);
  const tubeUniforms = {
    uTime: { value: 0 },
    uBoost: { value: 0 },
  };
  const tubeMat = new THREE.ShaderMaterial({
    uniforms: tubeUniforms,
    transparent: true,
    depthWrite: false,
    blending: THREE.AdditiveBlending,
    vertexShader: `
      varying vec2 vUv;
      void main() {
        vUv = uv;
        gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0);
      }
    `,
    fragmentShader: `
      uniform float uTime;
      uniform float uBoost;
      varying vec2 vUv;
      void main() {
        float flow = fract(vUv.x * 3.0 - uTime * 0.95);
        float pulse = smoothstep(0.0, 0.35, flow) * smoothstep(1.0, 0.45, flow);
        float edgeFade = smoothstep(0.0, 0.12, vUv.x) * smoothstep(1.0, 0.88, vUv.x);
        vec3 colStart = vec3(0.29, 0.87, 0.50); // Android emerald
        vec3 colMid = vec3(0.42, 0.71, 1.0);    // VideoToolbox NV12 cyan-blue
        vec3 colEnd = vec3(0.04, 0.46, 0.90);   // Metal electric blue
        vec3 color = mix(colStart, colMid, smoothstep(0.0, 0.55, vUv.x));
        color = mix(color, colEnd, smoothstep(0.55, 1.0, vUv.x));
        float alpha = (0.14 + pulse * (0.48 + uBoost * 0.55)) * edgeFade;
        gl_FragColor = vec4(color * (1.2 + uBoost * 0.8), alpha);
      }
    `,
  });
  const tube = new THREE.Mesh(tubeGeo, tubeMat);
  group.add(tube);

  // GPU photon packets streaming along the curve
  const particleCount = 220;
  const positions = new Float32Array(particleCount * 3);
  const colors = new Float32Array(particleCount * 3);
  const seeds = [];

  const c1 = new THREE.Color('#4ade80');
  const c2 = new THREE.Color('#6bb4ff');
  const c3 = new THREE.Color('#f4f7fb');
  const tmpColor = new THREE.Color();

  for (let i = 0; i < particleCount; i += 1) {
    seeds.push({
      offset: Math.random(),
      speed: 0.24 + Math.random() * 0.34,
      radial: 0.04 + Math.random() * 0.26,
      angle: Math.random() * Math.PI * 2,
      spin: (Math.random() - 0.5) * 2.2,
    });
  }

  const particleGeo = new THREE.BufferGeometry();
  particleGeo.setAttribute('position', new THREE.BufferAttribute(positions, 3));
  particleGeo.setAttribute('color', new THREE.BufferAttribute(colors, 3));

  const particleMat = new THREE.PointsMaterial({
    size: 0.068,
    vertexColors: true,
    transparent: true,
    opacity: 0.92,
    blending: THREE.AdditiveBlending,
    depthWrite: false,
  });

  const particles = new THREE.Points(particleGeo, particleMat);
  group.add(particles);

  const pt = new THREE.Vector3();
  const tan = new THREE.Vector3();
  const normal = new THREE.Vector3();
  const binormal = new THREE.Vector3();
  const up = new THREE.Vector3(0, 1, 0);

  function update(time, boost) {
    tubeUniforms.uTime.value = time;
    tubeUniforms.uBoost.value = boost;

    const posAttr = particleGeo.attributes.position;
    const colAttr = particleGeo.attributes.color;

    for (let i = 0; i < particleCount; i += 1) {
      const s = seeds[i];
      const rawT = s.offset + time * (s.speed + boost * 0.45);
      const t = ((rawT % 1) + 1) % 1;
      curve.getPointAt(t, pt);
      curve.getTangentAt(t, tan);
      normal.crossVectors(tan, up).normalize();
      binormal.crossVectors(tan, normal).normalize();

      const theta = s.angle + time * s.spin + t * 5.0;
      const spread = s.radial * Math.sin(t * Math.PI);
      const x = pt.x + (normal.x * Math.cos(theta) + binormal.x * Math.sin(theta)) * spread;
      const y = pt.y + (normal.y * Math.cos(theta) + binormal.y * Math.sin(theta)) * spread;
      const z = pt.z + (normal.z * Math.cos(theta) + binormal.z * Math.sin(theta)) * spread;

      posAttr.setXYZ(i, x, y, z);

      if (t < 0.5) {
        tmpColor.lerpColors(c1, c2, t * 2);
      } else {
        tmpColor.lerpColors(c2, c3, (t - 0.5) * 2);
      }
      colAttr.setXYZ(i, tmpColor.r, tmpColor.g, tmpColor.b);
    }
    posAttr.needsUpdate = true;
    colAttr.needsUpdate = true;
  }

  update(0, 0);
  return { group, update };
}

/**
 * Creates a subtle architectural grid floor shader for depth & spatial grounding.
 */
function createObsidianFloor() {
  const geo = new THREE.PlaneGeometry(24, 24);
  const mat = new THREE.ShaderMaterial({
    transparent: true,
    depthWrite: false,
    uniforms: {
      uTime: { value: 0 },
    },
    vertexShader: `
      varying vec2 vUv;
      void main() {
        vUv = uv;
        gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0);
      }
    `,
    fragmentShader: `
      uniform float uTime;
      varying vec2 vUv;
      void main() {
        vec2 centered = (vUv - 0.5) * 2.0;
        float dist = length(centered);
        float fade = smoothstep(0.95, 0.12, dist);
        vec2 gridUv = vUv * 28.0;
        vec2 line = abs(fract(gridUv - 0.5) - 0.5) / fwidth(gridUv);
        float grid = 1.0 - min(min(line.x, line.y), 1.0);
        float ring = smoothstep(0.03, 0.0, abs(dist - fract(uTime * 0.16)));
        vec3 baseCol = vec3(0.42, 0.71, 1.0);
        float alpha = (grid * 0.16 + ring * 0.14) * fade;
        gl_FragColor = vec4(baseCol, alpha);
      }
    `,
  });
  const mesh = new THREE.Mesh(geo, mat);
  mesh.rotation.x = -Math.PI / 2;
  mesh.position.y = -2.28;
  return { mesh, uniforms: mat.uniforms };
}

/**
 * Mounts and controls the interactive MetalCast 3D Stage.
 */
export function initMetalCastStage(container, { onInteraction } = {}) {
  const prefersReducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)').matches;

  const renderer = new THREE.WebGLRenderer({
    antialias: true,
    alpha: true,
    powerPreference: 'high-performance',
  });
  renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 2));
  renderer.toneMapping = THREE.ACESFilmicToneMapping;
  renderer.toneMappingExposure = 1.18;
  renderer.outputColorSpace = THREE.SRGBColorSpace;
  renderer.domElement.className = 'stage-canvas';
  renderer.domElement.setAttribute(
    'aria-label',
    'MetalCast 3D 交互投屏演示舞台：可拖拽旋转视角或点击设备屏幕触发实时零拷贝同步波纹'
  );
  container.replaceChildren(renderer.domElement);

  const scene = new THREE.Scene();

  // Procedural metallic studio lighting environment
  const pmrem = new THREE.PMREMGenerator(renderer);
  const envTexture = pmrem.fromScene(new RoomEnvironment(), 0.04).texture;
  scene.environment = envTexture;

  const camera = new THREE.PerspectiveCamera(34, 1, 0.1, 60);
  camera.position.set(0, 0.18, 9.4);

  // Sculpted three-point studio lights
  const keyLight = new THREE.DirectionalLight(0xeef6ff, 2.2);
  keyLight.position.set(4.5, 6.2, 6.5);
  scene.add(keyLight);

  const rimBlue = new THREE.PointLight(0x4ea8ff, 9.5, 16);
  rimBlue.position.set(-4.2, 2.2, -2.5);
  scene.add(rimBlue);

  const rimGreen = new THREE.PointLight(0x4ade80, 5.2, 14);
  rimGreen.position.set(4.2, -1.8, -2.0);
  scene.add(rimGreen);

  // Main stage pivot (rotates with drag / pointer parallax)
  const rig = new THREE.Group();
  rig.position.y = -0.08;
  scene.add(rig);

  // Live dynamic screen textures
  const primaryScreen = createAndroidScreenTexture({
    deviceLabel: 'Pixel 9 Pro · USB-C 3.2',
    accentColor: '#6bb4ff',
    secondaryColor: '#4ade80',
    badgeText: '60 FPS · NV12 0-Copy',
  });
  const followerScreenA = createAndroidScreenTexture({
    deviceLabel: 'Xiaomi 15 · Wi-Fi 6E',
    accentColor: '#ffb340',
    secondaryColor: '#4ade80',
    badgeText: '60 FPS · 自适应无线',
  });
  const followerScreenB = createAndroidScreenTexture({
    deviceLabel: 'MuMu 12 · 独立服务端',
    accentColor: '#a78bfa',
    secondaryColor: '#6bb4ff',
    badgeText: '30 FPS · 4 Mbps',
  });
  const inspectorScreen = createInspectorTexture();
  const compactDockTex = createCompactDockTexture();

  // Primary Android Phone (left)
  const phone = createTitaniumPhone(primaryScreen.texture, { scale: 1.0, trimTint: 0x3b4860 });
  phone.group.position.set(-2.05, 0.06, 0.12);
  phone.group.rotation.set(0.04, 0.34, -0.02);
  rig.add(phone.group);

  // Primary macOS MetalCast Mirror Window (right)
  const macWindow = createMacMirrorWindow(
    primaryScreen.texture,
    inspectorScreen.texture,
    compactDockTex
  );
  macWindow.root.position.set(1.38, 0.04, 0.16);
  macWindow.root.rotation.set(0.02, -0.22, 0);
  rig.add(macWindow.root);

  // Secondary Follower Phones (emerge smoothly in 'sync' mode)
  const followerA = createTitaniumPhone(followerScreenA.texture, { scale: 0.78, trimTint: 0x5c4728 });
  followerA.group.position.set(-3.9, -0.6, -2.4);
  followerA.group.scale.setScalar(0.001);
  rig.add(followerA.group);

  const followerB = createTitaniumPhone(followerScreenB.texture, { scale: 0.78, trimTint: 0x453b6b });
  followerB.group.position.set(4.1, -0.6, -2.4);
  followerB.group.scale.setScalar(0.001);
  rig.add(followerB.group);

  // Sync broadcast arc beams (visible in 'sync' mode)
  const syncArcMat = new THREE.LineBasicMaterial({
    color: 0xffb340,
    transparent: true,
    opacity: 0,
  });
  const syncArcA = new THREE.Line(
    new THREE.BufferGeometry().setFromPoints(
      new THREE.QuadraticBezierCurve3(
        new THREE.Vector3(1.1, 0.2, 0.2),
        new THREE.Vector3(-1.2, 2.2, -0.6),
        new THREE.Vector3(-3.35, 0.35, -1.1)
      ).getPoints(40)
    ),
    syncArcMat
  );
  const syncArcB = new THREE.Line(
    new THREE.BufferGeometry().setFromPoints(
      new THREE.QuadraticBezierCurve3(
        new THREE.Vector3(1.3, 0.2, 0.2),
        new THREE.Vector3(2.8, 2.0, -0.5),
        new THREE.Vector3(3.55, 0.32, -1.05)
      ).getPoints(40)
    ),
    syncArcMat
  );
  rig.add(syncArcA, syncArcB);

  // Zero-Copy NV12 -> Metal Conduit
  const conduit = createZeroCopyConduit();
  rig.add(conduit.group);

  // Architectural studio floor
  const floor = createObsidianFloor();
  scene.add(floor.mesh);

  // Ambient floating silicon dust motes
  const dustCount = 90;
  const dustPos = new Float32Array(dustCount * 3);
  for (let i = 0; i < dustCount; i += 1) {
    dustPos[i * 3] = (Math.random() - 0.5) * 14;
    dustPos[i * 3 + 1] = (Math.random() - 0.5) * 7;
    dustPos[i * 3 + 2] = (Math.random() - 0.5) * 8 - 1.5;
  }
  const dustGeo = new THREE.BufferGeometry();
  dustGeo.setAttribute('position', new THREE.BufferAttribute(dustPos, 3));
  const dustPoints = new THREE.Points(
    dustGeo,
    new THREE.PointsMaterial({
      color: 0x8ec5ff,
      size: 0.036,
      transparent: true,
      opacity: 0.42,
      blending: THREE.AdditiveBlending,
      depthWrite: false,
    })
  );
  scene.add(dustPoints);

  // Stage state
  let currentMode = 'workbench';
  let isPaused = prefersReducedMotion;
  let isInView = true;
  let boostEnergy = 0;
  let elapsed = 0;

  // Orbit & pointer parallax state
  let isDragging = false;
  let dragStartX = 0;
  let dragStartY = 0;
  let targetRotY = 0;
  let targetRotX = 0;
  let currentRotY = 0;
  let currentRotX = 0;
  let pointerHoverX = 0;
  let pointerHoverY = 0;
  let movedDuringDrag = false;

  const raycaster = new THREE.Raycaster();
  const pointerNdc = new THREE.Vector2();

  let baseCameraZ = 9.4;

  function resize() {
    const rect = container.getBoundingClientRect();
    const w = Math.max(1, Math.floor(rect.width));
    const h = Math.max(1, Math.floor(rect.height));
    camera.aspect = w / h;
    // Dynamically adjust camera distance on narrower viewports so all devices stay generously framed
    const narrowFactor = w < 640 ? 1.48 : w < 960 ? 1.2 : 1.0;
    baseCameraZ = 9.2 * narrowFactor;
    camera.position.z = currentMode === 'sync' ? baseCameraZ * 1.12 : baseCameraZ;
    camera.updateProjectionMatrix();
    renderer.setSize(w, h, false);
    renderFrame(0.016, true);
  }

  const resizeObserver = new ResizeObserver(() => resize());
  resizeObserver.observe(container);

  const visibilityObserver = new IntersectionObserver(
    (entries) => {
      isInView = entries.some((entry) => entry.isIntersecting);
    },
    { threshold: 0.02 }
  );
  visibilityObserver.observe(container);

  // Pointer interaction: drag to orbit + click on screen to fire synchronized tap ripple
  const dom = renderer.domElement;

  dom.addEventListener('pointerdown', (e) => {
    isDragging = true;
    movedDuringDrag = false;
    dragStartX = e.clientX;
    dragStartY = e.clientY;
    dom.setPointerCapture(e.pointerId);
  });

  dom.addEventListener('pointermove', (e) => {
    const rect = dom.getBoundingClientRect();
    pointerHoverX = ((e.clientX - rect.left) / rect.width - 0.5) * 2;
    pointerHoverY = ((e.clientY - rect.top) / rect.height - 0.5) * 2;

    if (isDragging) {
      const dx = e.clientX - dragStartX;
      const dy = e.clientY - dragStartY;
      if (Math.hypot(dx, dy) > 4) movedDuringDrag = true;
      dragStartX = e.clientX;
      dragStartY = e.clientY;
      targetRotY = THREE.MathUtils.clamp(targetRotY + dx * 0.0075, -0.78, 0.78);
      targetRotX = THREE.MathUtils.clamp(targetRotX + dy * 0.0055, -0.36, 0.36);
      if (isPaused) renderFrame(0.016, true);
    }
  });

  dom.addEventListener('pointerup', (e) => {
    if (!movedDuringDrag) {
      // Raycast click to trigger live zero-copy ripple across screens
      const rect = dom.getBoundingClientRect();
      pointerNdc.x = ((e.clientX - rect.left) / rect.width) * 2 - 1;
      pointerNdc.y = -((e.clientY - rect.top) / rect.height) * 2 + 1;
      raycaster.setFromCamera(pointerNdc, camera);
      const targets = [
        phone.screenMesh,
        macWindow.screenMesh,
        followerA.screenMesh,
        followerB.screenMesh,
      ];
      const hits = raycaster.intersectObjects(targets, false);
      const uv = hits.length > 0 && hits[0].uv ? hits[0].uv : { x: 0.5, y: 0.52 };
      triggerPulse(uv.x, uv.y);
      if (onInteraction) onInteraction('tap');
    }
    isDragging = false;
    if (dom.hasPointerCapture(e.pointerId)) {
      dom.releasePointerCapture(e.pointerId);
    }
  });

  dom.addEventListener('pointerleave', () => {
    pointerHoverX = 0;
    pointerHoverY = 0;
  });

  function triggerPulse(u = 0.5, v = 0.52) {
    boostEnergy = 1.0;
    const rippleCol = currentMode === 'sync' ? '#ffb340' : '#6bb4ff';
    primaryScreen.triggerRipple(u, v, rippleCol);
    if (currentMode === 'sync') {
      followerScreenA.triggerRipple(u, v, '#ffb340');
      followerScreenB.triggerRipple(u, v, '#ffb340');
    }
    if (isPaused) renderFrame(0.016, true);
  }

  function setMode(mode) {
    currentMode = mode;
    triggerPulse(0.5, 0.45);
    if (isPaused) {
      // Snap smoothly through several interpolation steps so paused users see the new 3D state immediately
      for (let i = 0; i < 40; i += 1) {
        updateTransforms(0.05);
      }
      renderFrame(0.016, true);
    }
  }

  function setPaused(paused) {
    isPaused = paused;
  }

  function resetCamera() {
    targetRotX = 0;
    targetRotY = 0;
    if (isPaused) renderFrame(0.016, true);
  }

  function updateTransforms(dt) {
    const lerpSpeed = Math.min(1, dt * 6.5);

    // Subtle float when not paused
    const floatA = isPaused ? 0 : Math.sin(elapsed * 1.1) * 0.08;
    const floatB = isPaused ? 0 : Math.cos(elapsed * 1.05 + 0.8) * 0.08;

    // Mode-specific 3D choreography targets
    const isWorkbench = currentMode === 'workbench';
    const isCompact = currentMode === 'compact';
    const isImmersive = currentMode === 'immersive';
    const isSync = currentMode === 'sync';

    // Pull camera smoothly back in Group Sync mode so all 3 devices & arcs have generous margin
    const targetCamZ = isSync ? baseCameraZ * 1.14 : isWorkbench ? baseCameraZ * 1.02 : baseCameraZ;
    camera.position.z = THREE.MathUtils.lerp(camera.position.z, targetCamZ, lerpSpeed);

    const phoneTargetX = isSync ? -1.45 : isWorkbench ? -2.28 : -1.92;
    const phoneTargetZ = isSync ? 0.35 : 0.12;
    phone.group.position.x = THREE.MathUtils.lerp(phone.group.position.x, phoneTargetX, lerpSpeed);
    phone.group.position.y = THREE.MathUtils.lerp(phone.group.position.y, 0.06 + floatA, lerpSpeed);
    phone.group.position.z = THREE.MathUtils.lerp(phone.group.position.z, phoneTargetZ, lerpSpeed);

    const macTargetX = isWorkbench ? 0.86 : isCompact ? 1.56 : isSync ? 1.38 : 1.72;
    macWindow.root.position.x = THREE.MathUtils.lerp(macWindow.root.position.x, macTargetX, lerpSpeed);
    macWindow.root.position.y = THREE.MathUtils.lerp(macWindow.root.position.y, 0.04 + floatB, lerpSpeed);

    // Workbench Inspector morph
    const inspScale = isWorkbench ? 1.0 : 0.001;
    const inspX = isWorkbench ? 1.78 : 0.85;
    macWindow.inspectorGroup.position.x = THREE.MathUtils.lerp(
      macWindow.inspectorGroup.position.x,
      inspX,
      lerpSpeed
    );
    macWindow.inspectorGroup.scale.x = THREE.MathUtils.lerp(
      macWindow.inspectorGroup.scale.x,
      inspScale,
      lerpSpeed
    );
    macWindow.inspectorGroup.scale.y = THREE.MathUtils.lerp(
      macWindow.inspectorGroup.scale.y,
      inspScale,
      lerpSpeed
    );
    macWindow.inspectorGroup.scale.z = THREE.MathUtils.lerp(
      macWindow.inspectorGroup.scale.z,
      inspScale,
      lerpSpeed
    );

    // Compact right dock morph
    const dockScale = isCompact ? 1.0 : 0.001;
    macWindow.compactDockGroup.scale.setScalar(
      THREE.MathUtils.lerp(macWindow.compactDockGroup.scale.x, dockScale, lerpSpeed)
    );

    // Titlebar vs Immersive top capsule pill
    const tbScale = isImmersive ? 0.001 : 1.0;
    macWindow.titlebarGroup.scale.y = THREE.MathUtils.lerp(
      macWindow.titlebarGroup.scale.y,
      tbScale,
      lerpSpeed
    );
    macWindow.immersivePill.material.opacity = THREE.MathUtils.lerp(
      macWindow.immersivePill.material.opacity,
      isImmersive ? 0.95 : 0.0,
      lerpSpeed
    );
    macWindow.borderMat.color.lerp(
      new THREE.Color(isSync ? 0xffb340 : isImmersive ? 0x93c5fd : 0x6bb4ff),
      lerpSpeed
    );

    // Multi-device Sync followers morph
    const followerScale = isSync ? 0.78 : 0.001;
    followerA.group.scale.setScalar(
      THREE.MathUtils.lerp(followerA.group.scale.x, followerScale, lerpSpeed)
    );
    followerB.group.scale.setScalar(
      THREE.MathUtils.lerp(followerB.group.scale.x, followerScale, lerpSpeed)
    );

    followerA.group.position.lerp(
      new THREE.Vector3(isSync ? -3.45 : -4.4, isSync ? 0.25 + floatB : -0.8, isSync ? -1.15 : -2.6),
      lerpSpeed
    );
    followerA.group.rotation.y = THREE.MathUtils.lerp(followerA.group.rotation.y, 0.48, lerpSpeed);

    followerB.group.position.lerp(
      new THREE.Vector3(isSync ? 3.55 : 4.5, isSync ? 0.22 + floatA : -0.8, isSync ? -1.1 : -2.6),
      lerpSpeed
    );
    followerB.group.rotation.y = THREE.MathUtils.lerp(followerB.group.rotation.y, -0.46, lerpSpeed);

    syncArcMat.opacity = THREE.MathUtils.lerp(syncArcMat.opacity, isSync ? 0.78 : 0.0, lerpSpeed);

    // Smooth rig orientation (drag offset + gentle pointer parallax)
    const parallaxY = isDragging || isPaused ? 0 : pointerHoverX * 0.14;
    const parallaxX = isDragging || isPaused ? 0 : pointerHoverY * 0.08;
    currentRotY = THREE.MathUtils.lerp(currentRotY, targetRotY + parallaxY, lerpSpeed);
    currentRotX = THREE.MathUtils.lerp(currentRotX, targetRotX + parallaxX, lerpSpeed);

    rig.rotation.y = currentRotY;
    rig.rotation.x = currentRotX;
  }

  let screenFrameAccum = 0;

  function renderFrame(dt, force = false) {
    if (!force && (!isInView || isPaused)) return;

    if (!isPaused) {
      elapsed += dt;
      boostEnergy = Math.max(0, boostEnergy - dt * 1.35);
    }

    updateTransforms(dt);
    conduit.update(elapsed, boostEnergy);
    floor.uniforms.uTime.value = elapsed;
    dustPoints.rotation.y = elapsed * 0.04;

    // Update CanvasTextures at ~30fps for buttery performance with zero CPU waste
    screenFrameAccum += dt;
    if (force || screenFrameAccum >= 0.033) {
      const stepDt = force ? 0.033 : screenFrameAccum;
      screenFrameAccum = 0;
      primaryScreen.render(elapsed, stepDt, currentMode);
      if (currentMode === 'workbench') {
        inspectorScreen.render(elapsed);
      }
      if (currentMode === 'sync') {
        followerScreenA.render(elapsed + 1.2, stepDt, currentMode);
        followerScreenB.render(elapsed + 2.5, stepDt, currentMode);
      }
    }

    renderer.render(scene, camera);
  }

  let lastTime = performance.now();
  let rafId = 0;

  function loop(now) {
    rafId = requestAnimationFrame(loop);
    const dt = Math.max(0, Math.min(0.05, (now - lastTime) / 1000));
    lastTime = now;
    renderFrame(dt, false);
  }

  resize();
  // Fire one welcome ripple on load
  if (!prefersReducedMotion) {
    setTimeout(() => triggerPulse(0.54, 0.44), 600);
  }
  rafId = requestAnimationFrame(loop);

  return {
    setMode,
    setPaused,
    triggerPulse,
    resetCamera,
    isPaused: () => isPaused,
    destroy() {
      cancelAnimationFrame(rafId);
      resizeObserver.disconnect();
      visibilityObserver.disconnect();
      pmrem.dispose();
      envTexture.dispose();
      renderer.dispose();
    },
  };
}
