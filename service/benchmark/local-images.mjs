// Local pixel tests only. Pass the host's sharp implementation explicitly.
// No filesystem access, remote images, Worker bindings or API credentials.
export function localImages(sharp, onRender = () => {}) {
  const read = async (stream) => Buffer.from(await new Response(stream).arrayBuffer());
  return {
    async info(stream) {
      const { width, height, format } = await sharp(await read(stream)).metadata();
      return { width, height, format: "image/" + format };
    },
    input(stream) {
      const steps = [];
      return {
        transform(step) {
          steps.push(step);
          return this;
        },
        async output({ quality }) {
          let data = await read(stream);
          for (const step of steps) {
            let operation = sharp(data);
            if (step.trim) {
              const { left, top, right, bottom } = step.trim;
              const { width, height } = await operation.metadata();
              operation = operation.extract({ left, top, width: width - left - right, height: height - top - bottom });
            }
            if (step.flip === "h") operation = operation.flop();
            if (step.flip === "v") operation = operation.flip();
            if (step.rotate) operation = operation.rotate(step.rotate);
            if (step.width) operation = operation.resize(step.width, step.height, { fit: "fill" });
            if (step.saturation !== undefined) operation = operation.modulate({ saturation: step.saturation });
            if (step.brightness) operation = operation.modulate({ brightness: step.brightness });
            if (step.contrast) operation = operation.linear(step.contrast, 128 * (1 - step.contrast));
            if (step.gamma) operation = operation.gamma(step.gamma, 1);
            if (step.sharpen) operation = operation.sharpen({ sigma: step.sharpen });
            data = await operation.png().toBuffer();
          }
          const jpeg = await sharp(data).jpeg({ quality }).toBuffer();
          onRender(steps);
          return { response: () => new Response(jpeg) };
        },
      };
    },
  };
}
