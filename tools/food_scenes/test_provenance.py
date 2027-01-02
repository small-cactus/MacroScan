"""Check resumption and data loss controls without a rendering job."""
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from provenance import ESSENTIAL,ROOT,check_completed,outside_repo,seal,sha256,verify


class BundleChecks(unittest.TestCase):
    def test_storage(self):
        with self.assertRaises(ValueError): outside_repo(ROOT/'some'/'outputs')
        with TemporaryDirectory() as tmp:
            here=Path(tmp)
            (here/'redirect').symlink_to(ROOT)
            with self.assertRaises(ValueError): outside_repo(here/'redirect'/'outputs')
            self.assertEqual(outside_repo(here),here.resolve())

    def test_changed_files(self):
        with TemporaryDirectory() as tmp:
            root=Path(tmp)
            for name in ESSENTIAL: (root/name).write_bytes(name.encode())
            seal(root)
            verify(root)
            expected=sha256(root/'VALIDATED')
            (root/'depth.npz').write_bytes(b'changed')
            with self.assertRaises(ValueError): verify(root)
            seal(root)
            with self.assertRaises(ValueError): verify(root,expected)
            (root/'photo.jpg').unlink()
            with self.assertRaises(ValueError): seal(root)
            with self.assertRaises(ValueError): verify(root)
            (root/'photo.jpg').symlink_to(root/'rgb.exr')
            with self.assertRaises(ValueError): seal(root)

    def test_scenes(self):
        with TemporaryDirectory() as tmp:
            root=Path(tmp)
            frame=root/'grouped'
            frame.mkdir()
            for name in ESSENTIAL: (frame/name).write_bytes(b'x')
            meal=dict(seed=142,vessel='plate',recipe='berries')
            label=dict(**meal,view=0,layout='grouped',generator=dict(source='test'))
            (frame/'scene.json').write_text(json.dumps(label))
            seal(frame)
            d=dict(meal=meal,frames=[dict(path='grouped',layout='grouped',view=0,
                                          seal_sha256=sha256(frame/'VALIDATED'))])
            index=root/'complete.json'
            index.write_text(json.dumps(d))
            def verify_scene(): check_completed(root,meal,['grouped'],1,'test')
            verify_scene()
            with self.assertRaises(ValueError): check_completed(root,meal,['grouped'],2,'test')
            with self.assertRaises(ValueError): check_completed(root,meal,['grouped'],1,'other')
            d['frames'][0]['path']='grouped/../grouped'
            index.write_text(json.dumps(d))
            with self.assertRaises(ValueError): verify_scene()
            d['frames']=[]
            index.write_text(json.dumps(d))
            with self.assertRaises(ValueError): verify_scene()
