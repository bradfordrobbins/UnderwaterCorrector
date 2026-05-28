//
//  GuidedFilter.swift
//  UnderwaterCorrector
//
//  Edge-preserving guided filter kernel shared by noise reduction and sharpening stages.
//

import CoreImage

enum GuidedFilterKernel {
    nonisolated static let shared: CIKernel? = {
        let source = """
        kernel vec4 guidedFilterKernel(sampler image, float denoiseStrength, float sharpenStrength) {
            vec2 coord = samplerCoord(image);
            vec4 center = sample(image, coord);
            
            const float spatial[9] = float[9](
                0.0751136, 0.123841, 0.0751136,
                0.123841,  0.20418,  0.123841,
                0.0751136, 0.123841, 0.0751136
            );
            
            const vec2 offsets[9] = vec2[9](
                vec2(-1.0, -1.0), vec2(0.0, -1.0), vec2(1.0, -1.0),
                vec2(-1.0,  0.0), vec2(0.0,  0.0), vec2(1.0,  0.0),
                vec2(-1.0,  1.0), vec2(0.0,  1.0), vec2(1.0,  1.0)
            );
            
            float dStrength = clamp(denoiseStrength, 0.0, 1.0);
            float sStrength = clamp(sharpenStrength, 0.0, 1.0);
            float rangeSigma = mix(0.5, 0.08, dStrength);
            float sigmaSq = rangeSigma * rangeSigma + 1e-5;
            
            vec3 accum = vec3(0.0);
            float totalWeight = 0.0;
            
            for (int i = 0; i < 9; ++i) {
                vec4 neighbor = sample(image, coord + offsets[i]);
                vec3 diff = neighbor.rgb - center.rgb;
                float rangeWeight = exp(-(dot(diff, diff)) / sigmaSq);
                float weight = spatial[i] * rangeWeight;
                accum += neighbor.rgb * weight;
                totalWeight += weight;
            }
            
            vec3 smoothResult = center.rgb;
            if (totalWeight > 1e-5) {
                smoothResult = accum / totalWeight;
            }
            
            vec3 denoisedResult = mix(center.rgb, smoothResult, dStrength);
            vec3 detailResult = center.rgb - smoothResult;
            vec3 finalResult = denoisedResult + detailResult * sStrength;
            
            return vec4(clamp(finalResult, 0.0, 1.0), center.a);
        }
        """
        return CIKernel(source: source)
    }()
}

