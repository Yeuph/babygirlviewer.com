# Second Life data files used by OpenGirl (LGPL 2.1)

OpenGirl contains data taken from two data files of the Second Life viewer. Linden Lab publishes those files
under the GNU Lesser General Public License, version 2.1. This folder holds both files exactly as Linden Lab
publishes them, so you can get the source of that data from the same place you get OpenGirl.

| File | What OpenGirl takes from it | sha256 |
|------|-----------------------------|--------|
| `avatar_lad.xml` | The avatar shape and appearance parameters. Our script `tools/extract_visual_params.py` turns them into the table in `src/Viewer/VisualParamData.hs`. Also the attachment point names, joints, positions and rotations in `src/Viewer/Skeleton.hs`. | `ace7a7aebac5bee593d2ec2f5a487404cf53859e54537d00e53173c8fa1ee2cd` |
| `avatar_skeleton.xml` | The avatar's joint names, parents and positions, and the collision volume scales and rotations, in `src/Viewer/Skeleton.hs`. | `adf352f0f4a65f19cbfd4665fc71c0450bc0a23a489ac6eb52987e343f221e19` |

## Where these copies come from

Linden Lab's public viewer repository, <https://github.com/secondlife/viewer>, branch `develop` at commit
`7cf7086aa95a87aa6eee6c4cfcef1bf9979b835d`, folder `indra/newview/character/`. We did not change either file.

## How we checked that they match what is in OpenGirl

Checked on 2026-12-09 against OpenGirl source commit `0c9d00837`:

- Our script `tools/extract_visual_params.py`, run on this `avatar_lad.xml`, makes a table identical to the one
  in OpenGirl. Only the line endings differ, because the script ran on Windows.
- OpenGirl's `src/Viewer/Skeleton.hs` was typed in by hand, not generated, so we compared it value by value.
  All 158 joint names, parents and positions, all 26 collision volume scales and rotations, and all 11 body
  height values equal the values in these two files. So do the name and position (to within a millimetre) of
  all 47 attachment points OpenGirl lists, and the rotation of the 3 that have one.
- There are four differences in how OpenGirl stores this data:
  1. OpenGirl keeps the pelvis at the origin of its skeleton table and stores the pelvis height (1.067 m) as a
     separate value.
  2. OpenGirl numbers the left-leg and right-leg collision volumes in the opposite order to Linden's file.
  3. OpenGirl hangs the "Avatar Center" attachment point on the pelvis joint. Linden's file hangs it on the
     root joint, and OpenGirl has no separate root joint.
  4. OpenGirl leaves out the eight HUD attachment points (numbers 31 to 38).

## Licence

The full text of the GNU Lesser General Public License, version 2.1 is in `LGPL-2.1.txt` in this folder.
