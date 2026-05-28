#!/usr/bin/env python3
"""
Generate all required iOS app icon sizes from a 1024x1024 source image.
Usage: python3 generate_app_icons.py <path_to_1024x1024_source_image.png>
"""

import sys
import os
from PIL import Image

# Icon sizes required for iPad app
ICON_SIZES = [
    # iPhone (for universal app)
    ("AppIcon-20x20@2x.png", 40, 40),
    ("AppIcon-20x20@3x.png", 60, 60),
    ("AppIcon-29x29@2x.png", 58, 58),
    ("AppIcon-29x29@3x.png", 87, 87),
    ("AppIcon-40x40@2x.png", 80, 80),
    ("AppIcon-40x40@3x.png", 120, 120),
    ("AppIcon-60x60@2x.png", 120, 120),
    ("AppIcon-60x60@3x.png", 180, 180),
    
    # iPad
    ("AppIcon-20x20@1x.png", 20, 20),
    ("AppIcon-20x20@2x.png", 40, 40),
    ("AppIcon-29x29@1x.png", 29, 29),
    ("AppIcon-29x29@2x.png", 58, 58),
    ("AppIcon-40x40@1x.png", 40, 40),
    ("AppIcon-40x40@2x.png", 80, 80),
    ("AppIcon-76x76@1x.png", 76, 76),
    ("AppIcon-76x76@2x.png", 152, 152),
    ("AppIcon-83.5x83.5@2x.png", 167, 167),
    
    # App Store
    ("AppIcon-1024x1024.png", 1024, 1024),
]

def generate_icons(source_path, output_dir):
    """Generate all icon sizes from source image."""
    
    # Load source image
    try:
        source = Image.open(source_path)
    except Exception as e:
        print(f"Error loading source image: {e}")
        return False
    
    # Verify source is 1024x1024
    if source.size != (1024, 1024):
        print(f"Warning: Source image is {source.size}, expected (1024, 1024)")
        print("Resizing to 1024x1024...")
        source = source.resize((1024, 1024), Image.Resampling.LANCZOS)
    
    # Convert to RGBA if needed
    if source.mode != 'RGBA':
        source = source.convert('RGBA')
    
    # Create output directory if it doesn't exist
    os.makedirs(output_dir, exist_ok=True)
    
    print(f"Generating icons from {source_path}...")
    print(f"Output directory: {output_dir}\n")
    
    # Generate each size
    for filename, width, height in ICON_SIZES:
        output_path = os.path.join(output_dir, filename)
        
        # Resize with high-quality resampling
        resized = source.resize((width, height), Image.Resampling.LANCZOS)
        
        # Convert back to RGB for PNG (remove alpha if not needed)
        if 'A' in resized.mode:
            # iOS icons should not have transparency
            # Create white background
            rgb_image = Image.new('RGB', resized.size, (255, 255, 255))
            rgb_image.paste(resized, mask=resized.split()[3] if resized.mode == 'RGBA' else None)
            resized = rgb_image
        
        # Save
        resized.save(output_path, 'PNG', optimize=True)
        print(f"✓ Generated {filename} ({width}x{height})")
    
    print(f"\n✓ Successfully generated {len(ICON_SIZES)} icon files!")
    print(f"\nNext steps:")
    print(f"1. Copy all generated PNG files to:")
    print(f"   {output_dir}")
    print(f"2. In Xcode, open Assets.xcassets")
    print(f"3. Select AppIcon")
    print(f"4. Drag and drop the icons to their corresponding slots")
    print(f"   OR simply copy all files to the AppIcon.appiconset folder")
    
    return True

if __name__ == "__main__":
    if len(sys.argv) < 2:
        print("Usage: python3 generate_app_icons.py <path_to_1024x1024_source_image.png>")
        print("\nExample:")
        print("  python3 generate_app_icons.py /path/to/icon.png")
        sys.exit(1)
    
    source_path = sys.argv[1]
    
    if not os.path.exists(source_path):
        print(f"Error: Source image not found: {source_path}")
        sys.exit(1)
    
    # Output to the AppIcon asset catalog
    script_dir = os.path.dirname(os.path.abspath(__file__))
    output_dir = os.path.join(
        script_dir,
        "UnderwaterCorrector",
        "Assets.xcassets",
        "AppIcon.appiconset"
    )
    
    generate_icons(source_path, output_dir)

